// SPDX-License-Identifier: AGPL-3.0-only
package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"path"
	"strings"
	"time"

	baidu "github.com/OpenListTeam/OpenList/v4/drivers/baidu_netdisk"
	"github.com/OpenListTeam/OpenList/v4/internal/errs"
	"github.com/OpenListTeam/OpenList/v4/internal/model"
	upstream "github.com/OpenListTeam/OpenList/v4/internal/net"
	"github.com/OpenListTeam/OpenList/v4/internal/op"
	"github.com/OpenListTeam/OpenList/v4/server/common"
)

// All accounting stays on the loopback response. No URL, path, token or
// upstream error string enters the timing header.
type traceKey struct{}
type readTrace struct {
	directory                       string
	queued, listing, link, upstream time.Duration
	lists, links                    int
}

func observe(ctx context.Context) *readTrace {
	t, _ := ctx.Value(traceKey{}).(*readTrace)
	return t
}

type timedWriter struct {
	http.ResponseWriter
	trace *readTrace
}

func (w timedWriter) WriteHeader(code int) {
	t := w.trace
	w.Header().Set("X-TaleTin-Ms", fmt.Sprintf("%d %d %d %d %d %d",
		t.queued.Milliseconds(), t.listing.Milliseconds(), t.link.Milliseconds(), t.upstream.Milliseconds(), t.lists, t.links))
	w.ResponseWriter.WriteHeader(code)
}

// OpenList's Baidu driver can rotate its token inside List or Link. Only
// those calls need to be serialized. The reusable URL has no mutable token.
type readerDrive struct {
	baidu.BaiduNetdisk
	gate chan struct{}
}

func (d *readerDrive) enter(ctx context.Context) error {
	start := time.Now()
	select {
	case d.gate <- struct{}{}:
		if t := observe(ctx); t != nil {
			t.queued += time.Since(start)
		}
		if err := ctx.Err(); err != nil {
			<-d.gate
			return err
		}
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (d *readerDrive) List(ctx context.Context, dir model.Obj, args model.ListArgs) ([]model.Obj, error) {
	if err := d.enter(ctx); err != nil {
		return nil, err
	}
	defer func() { <-d.gate }()
	start := time.Now()
	objs, err := d.BaiduNetdisk.List(ctx, dir, args)
	if t := observe(ctx); t != nil {
		t.listing += time.Since(start)
		t.lists++
	}
	return objs, err
}
func (d *readerDrive) Link(ctx context.Context, file model.Obj, args model.LinkArgs) (*model.Link, error) {
	if err := d.enter(ctx); err != nil {
		return nil, err
	}
	defer func() { <-d.gate }()
	start := time.Now()
	link, err := d.BaiduNetdisk.Link(ctx, file, args)
	if t := observe(ctx); t != nil {
		t.link += time.Since(start)
		t.links++
	}
	return link, err
}

// Baidu lists by full directory path. Only synthesize the directory object
// needed for that exact listing. Files still come from an authenticated list.
func (d *readerDrive) Get(ctx context.Context, name string) (model.Obj, error) {
	if t := observe(ctx); t != nil && t.directory != "" && t.directory == name {
		return &model.Object{Name: path.Base(name), Path: name, IsFolder: true}, nil
	}
	return nil, errs.NotImplement
}

func (s *session) read(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	t := &readTrace{}
	r = r.WithContext(context.WithValue(r.Context(), traceKey{}, t))
	if s.timing {
		w = timedWriter{w, t}
	}
	// The diagnostic control reproduces the original lock and zero directory TTL.
	if s.serial {
		s.Lock()
		defer s.Unlock()
	} else {
		select {
		case s.slots <- struct{}{}:
			defer func() { <-s.slots }()
		case <-r.Context().Done():
			return
		}
		s.RLock()
		defer s.RUnlock()
	}
	t.queued = time.Since(start)
	if s.closed || r.Context().Err() != nil {
		w.WriteHeader(http.StatusGone)
		return
	}
	if s.serial {
		s.dav.ServeHTTP(w, r)
		return
	}

	name := path.Clean(strings.TrimPrefix(r.URL.Path, "/dav"))
	t.directory = path.Dir(name)
	if r.Method == "PROPFIND" {
		if r.Header.Get("Depth") == "1" {
			t.directory = name
		}
		// Explicit list/stat is the version check, including a manual refresh.
		op.Cache.DeleteDirectory(s.drive, t.directory)
		s.dav.ServeHTTP(w, r)
		return
	}
	s.transfer(w, r, name)
}

// The server has exactly one authenticated read-only mount. Resolve only
// relative to its driver. Use OpenList's own link cache and HTTP proxy. The
// version key keeps a replacement at the same path from using the old URL.
func (s *session) transfer(w http.ResponseWriter, r *http.Request, name string) {
	ctx := r.Context()
	for attempt := 0; attempt < 2; attempt++ {
		obj, err := op.Get(ctx, s.drive, name)
		if err != nil {
			if errs.IsNotFoundError(err) {
				w.WriteHeader(404)
			} else {
				w.WriteHeader(502)
			}
			return
		}
		if obj.IsDir() {
			w.WriteHeader(405)
			return
		}
		tag := common.GetEtag(obj, obj.GetSize())
		if match := r.Header.Get("If-Match"); match != "" && match != "*" && match != tag {
			w.WriteHeader(412)
			return
		}
		if r.Header.Get("X-TaleTin-Preview") == "1" {
			servePreview(w, r, obj, tag)
			return
		}
		key := obj.GetID() + "/" + tag
		link, resolved, err := op.Link(ctx, s.drive, name, model.LinkArgs{Header: r.Header, Type: key})
		if err != nil {
			w.WriteHeader(502)
			return
		}
		if resolved.GetID() != obj.GetID() || common.GetEtag(resolved, resolved.GetSize()) != tag {
			link.Close()
			w.WriteHeader(412)
			return
		}
		err = common.Proxy(w, r, link, resolved)
		link.Close()
		if err == nil || ctx.Err() != nil {
			return
		}
		var status upstream.HttpStatusCodeError
		if errors.As(err, &status) {
			// No response bytes have been published when the upstream rejected
			// the temporary URL. Invalidate once, then re-check the file version.
			if attempt == 0 && (status == 401 || status == 403 || status == 410) {
				op.Cache.DeleteDirectoryTree(s.drive, path.Dir(name))
				continue
			}
			w.WriteHeader(int(status))
			return
		}
		w.WriteHeader(500)
		return
	}
}

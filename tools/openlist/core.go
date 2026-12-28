// SPDX-License-Identifier: AGPL-3.0-only
// Only the Baidu driver and the upstream DAV handler are linked. There is no
// dashboard, anonymous user, admin API or persistent OpenList configuration.
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"
	"unsafe"

	baidu "github.com/OpenListTeam/OpenList/v4/drivers/baidu_netdisk"
	"github.com/OpenListTeam/OpenList/v4/drivers/base"
	"github.com/OpenListTeam/OpenList/v4/internal/conf"
	"github.com/OpenListTeam/OpenList/v4/internal/db"
	"github.com/OpenListTeam/OpenList/v4/internal/driver"
	"github.com/OpenListTeam/OpenList/v4/internal/model"
	upstream "github.com/OpenListTeam/OpenList/v4/internal/net"
	"github.com/OpenListTeam/OpenList/v4/internal/op"
	"github.com/OpenListTeam/OpenList/v4/server/webdav"
	"github.com/sirupsen/logrus"
	"gorm.io/driver/sqlite"
	"gorm.io/gorm"
	"gorm.io/gorm/logger"
)

func main() {}

type command struct {
	Method, Id, Access, Refresh string
	Timing, SerialProbe         bool
}
type result map[string]string
type session struct {
	sync.RWMutex
	drive               *readerDrive
	slots               chan struct{}
	timing, serial      bool
	storage             uint
	root, password, url string
	server              *http.Server
	dav                 http.Handler
	closed              bool
}

var registry = struct {
	sync.Mutex
	sessions map[string]*session
}{sessions: make(map[string]*session)}

var initialize = sync.OnceValue(func() error {
	logrus.SetOutput(io.Discard)
	conf.Conf = conf.DefaultConfig("")
	conf.Conf.Database.Type = "sqlite3"
	conn, err := gorm.Open(sqlite.Open("file:taletin?mode=memory&cache=shared"), &gorm.Config{Logger: logger.Discard})
	if err != nil {
		return err
	}
	db.Init(conn)
	base.InitClient()
	op.RegisterDriver(func() driver.Driver { return &readerDrive{gate: make(chan struct{}, 1)} })
	base.NoRedirectClient.SetTimeout(30 * time.Second)
	// The first response from the driver must already be a partial response.
	// Do not enable OpenList's optional read-and-discard range emulation.
	client := upstream.HttpClient()
	client.Transport = strictRanges{client.Transport}
	return nil
})

type strictRanges struct{ http.RoundTripper }

func (s strictRanges) RoundTrip(r *http.Request) (*http.Response, error) {
	// OpenList generates DAV ETags from the modification time and size. A CDN
	// tag identifies a different resource, so never forward a synthetic tag.
	r.Header.Del("If-Match")
	start := time.Now()
	res, err := s.RoundTripper.RoundTrip(r)
	if t := observe(r.Context()); t != nil {
		t.upstream += time.Since(start)
	}
	if err == nil {
		res.Header.Del("Etag")
	}
	if err == nil && r.Header.Get("Range") != "" && res.StatusCode == 200 {
		res.Body.Close()
		return nil, errors.New("unsupported range")
	}
	return res, err
}

func (s *session) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	user, pw, ok := r.BasicAuth()
	if !ok || user != "reader" || subtle.ConstantTimeCompare([]byte(pw), []byte(s.password)) != 1 {
		w.WriteHeader(401)
		return
	}
	if !strings.HasPrefix(r.URL.Path, "/dav/") || strings.Contains(r.URL.Path, "\\") {
		w.WriteHeader(404)
		return
	}
	for _, part := range strings.Split(r.URL.Path, "/") {
		if part == ".." || part == "." {
			w.WriteHeader(400)
			return
		}
	}
	switch r.Method {
	case "GET", "HEAD":
	case "PROPFIND":
		depth := r.Header.Get("Depth")
		if depth != "0" && depth != "1" {
			w.WriteHeader(403)
			return
		}
	default:
		w.WriteHeader(405)
		return
	}
	r.Header.Del("Authorization")
	r.Body = http.MaxBytesReader(w, r.Body, 16<<10)
	ctx := context.WithValue(r.Context(), conf.UserKey, &model.User{BasePath: s.root, Role: model.GENERAL, Permission: 1 << 8})
	s.read(w, r.WithContext(ctx))
}

func mount(c command) (*session, error) {
	if err := initialize(); err != nil {
		return nil, err
	}
	if c.Refresh == "" {
		return nil, errors.New("missing grant")
	}
	root := "/" + hex.EncodeToString(randBytes(16))
	settings, _ := json.Marshal(map[string]any{
		"root_folder_path": "/", "download_api": "official", "use_online_api": true,
		"api_url_address": "https://api.oplist.org/baiduyun/renewapi",
		"AccessToken":     c.Access, "refresh_token": c.Refresh, "order_by": "name", "order_direction": "asc",
	})
	storage := model.Storage{MountPath: root, Driver: "BaiduNetdisk", DisableIndex: true, Addition: string(settings),
		Proxy: model.Proxy{WebProxy: true, WebdavPolicy: "native_proxy"}}
	if !c.SerialProbe {
		// Keep the current directory between byte ranges. PROPFIND still revalidates it.
		storage.CacheExpiration = 2
	}
	id, err := op.CreateStorage(context.Background(), storage)
	if err != nil {
		if id != 0 {
			op.DeleteStorageById(context.Background(), id)
		}
		return nil, err
	}
	mounted, err := op.GetStorageByMountPath(root)
	if err != nil {
		op.DeleteStorageById(context.Background(), id)
		return nil, err
	}
	drive := mounted.(*readerDrive)
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		op.DeleteStorageById(context.Background(), id)
		return nil, err
	}
	s := &session{root: root, storage: id, drive: drive, timing: c.Timing, serial: c.SerialProbe, slots: make(chan struct{}, 4), password: hex.EncodeToString(randBytes(32)), url: "http://" + listener.Addr().String() + "/dav/",
		dav: &webdav.Handler{Prefix: "/dav", LockSystem: webdav.NewMemLS()}}
	s.server = &http.Server{Handler: s, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16 << 10}
	go s.server.Serve(listener)
	return s, nil
}
func randBytes(size int) []byte { b := make([]byte, size); rand.Read(b); return b }

func invoke(c command) result {
	registry.Lock()
	defer registry.Unlock()
	s := registry.sessions[c.Id]
	if c.Method == "stop" {
		if s != nil {
			s.server.Close()
			s.Lock()
			s.closed = true
			op.DeleteStorageById(context.Background(), s.storage)
			s.Unlock()
			delete(registry.sessions, c.Id)
		}
		return result{}
	}
	if s == nil && c.Method == "start" {
		var err error
		s, err = mount(c)
		if err != nil {
			return result{"error": "mount"}
		}
		registry.sessions[c.Id] = s
	}
	if s == nil {
		return result{"error": "closed"}
	}
	// State only shares the token gate with List/Link. An active CDN stream has no mutable credentials.
	s.drive.gate <- struct{}{}
	defer func() { <-s.drive.gate }()
	grant := s.drive.GetAddition().(*baidu.Addition)
	return result{"url": s.url, "password": s.password, "access": grant.AccessToken, "refresh": grant.RefreshToken}
}

//export TaleTinOpenList
func TaleTinOpenList(input *C.char) (out *C.char) {
	defer func() {
		if recover() != nil {
			out = C.CString("{\"error\":\"native\"}")
		}
	}()
	var c command
	if json.Unmarshal([]byte(C.GoString(input)), &c) != nil || c.Id == "" {
		return C.CString("{\"error\":\"input\"}")
	}
	b, _ := json.Marshal(invoke(c))
	return C.CString(string(b))
}

//export TaleTinFree
func TaleTinFree(p *C.char) { C.free(unsafe.Pointer(p)) }

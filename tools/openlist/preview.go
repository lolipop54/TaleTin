// SPDX-License-Identifier: AGPL-3.0-only
package main

import (
	"context"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/OpenListTeam/OpenList/v4/internal/model"
)

// The stock Init queries membership for upload sizing. This mount cannot
// upload. List remains the authenticated account check and rotates tokens.
func (d *readerDrive) Init(context.Context) error { return nil }

// Only use the thumbnail issued by the driver for the resolved file. Never
// accept an URL from the DAV client or forward local credentials or cookies.
func previewAddress(raw string) *url.URL {
	u, err := url.Parse(raw)
	if err != nil || u.User != nil || u.Port() != "" || (u.Scheme != "https" && u.Scheme != "http") {
		return nil
	}
	host := strings.ToLower(u.Hostname())
	for _, suffix := range []string{".baidu.com", ".baidupcs.com", ".bdstatic.com", ".bcebos.com"} {
		if strings.HasSuffix(host, suffix) {
			u.Scheme = "https"
			return u
		}
	}
	return nil
}

var previewClient = &http.Client{
	Timeout: 4 * time.Second,
	CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) > 2 || req.URL.Scheme != "https" || previewAddress(req.URL.String()) == nil {
			return http.ErrUseLastResponse
		}
		return nil
	},
}

func servePreview(w http.ResponseWriter, r *http.Request, obj model.Obj, tag string) {
	raw, _ := model.GetThumb(obj)
	u := previewAddress(raw)
	if u == nil {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	req, err := http.NewRequestWithContext(r.Context(), http.MethodGet, u.String(), nil)
	if err != nil {
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	req.Header.Set("User-Agent", "pan.baidu.com")
	res, err := previewClient.Do(req)
	if err != nil {
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	defer res.Body.Close()
	const limit = 2 << 20
	if res.StatusCode != 200 || res.ContentLength > limit {
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	data, err := io.ReadAll(io.LimitReader(res.Body, limit+1))
	if err != nil || len(data) > limit || !strings.HasPrefix(http.DetectContentType(data), "image/") {
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	w.Header().Set("ETag", tag)
	w.Header().Set("Content-Type", http.DetectContentType(data))
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(data)
}

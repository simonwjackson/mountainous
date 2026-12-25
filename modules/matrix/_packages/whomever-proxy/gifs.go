package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"unicode/utf8"
)

const (
	klipy          = "https://api.klipy.com/api/v1/"
	gifsAtOnce     = 24
	maxQueryLength = 200
	maxGIFPage     = 200
	smallBytes     = 500 << 10
)

// GIFs asks KLIPY for GIFs. The key is a part of KLIPY's addresses, so no
// address of it may reach a log. KLIPY hears the words and nothing about who
// types them.
type GIFs struct {
	base *url.URL
	key  string
}

// NewGIFs is nil without a key: then nobody can search.
func NewGIFs(base, key string) *GIFs {
	key = strings.TrimSpace(key)
	at, err := url.Parse(base)
	if err != nil || key == "" {
		return nil
	}
	return &GIFs{base: at, key: key}
}

// GIFPage is an answer to the app.
type GIFPage struct {
	GIFs []GIF   `json:"gifs"`
	Next *string `json:"next"`
	By   string  `json:"by"`
}

type GIF struct {
	Words string  `json:"words"`
	Small Picture `json:"small"`
	Whole Picture `json:"whole"`
}

type klipyFile struct {
	URL    string `json:"url"`
	Width  int    `json:"width"`
	Height int    `json:"height"`
	Size   int64  `json:"size"`
}

type klipyAnswer struct {
	Data struct {
		Data []struct {
			Title string                          `json:"title"`
			File  map[string]map[string]klipyFile `json:"file"`
		} `json:"data"`
		Page    int  `json:"current_page"`
		HasNext bool `json:"has_next"`
	} `json:"data"`
}

// first is the first of these files, by size and format, that is there and
// not over most bytes.
func first(files map[string]map[string]klipyFile, most int64, wanted ...[2]string) (Picture, bool) {
	for _, w := range wanted {
		f := files[w[0]][w[1]]
		if strings.HasPrefix(f.URL, "https://") && f.Size <= most && f.Width > 0 && f.Height > 0 {
			return Picture{URL: f.URL, Width: f.Width, Height: f.Height}, true
		}
	}
	return Picture{}, false
}

func (s *server) searchGIFs(w http.ResponseWriter, r *http.Request) *Failure {
	if s.gifs == nil {
		return noGIFs
	}
	var body struct {
		Query string  `json:"query"`
		After *string `json:"after"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 16<<10)).Decode(&body); err != nil {
		return badRequest
	}
	words, page := strings.TrimSpace(body.Query), 1
	if utf8.RuneCountInString(words) > maxQueryLength {
		return badRequest
	}
	if body.After != nil {
		n, err := strconv.Atoi(*body.After)
		if err != nil || n < 1 || n > maxGIFPage {
			return badRequest
		}
		page = n
	}
	response, failure := s.fetcher.Get(r.Context(), s.gifs.address(words, page), "application/json")
	if failure != nil {
		return failure
	}
	defer response.Body.Close()
	var said klipyAnswer
	if err := json.NewDecoder(io.LimitReader(response.Body, s.limits.PageBytes)).Decode(&said); err != nil {
		if r.Context().Err() != nil {
			return tooSlow
		}
		return siteError
	}
	answer := GIFPage{GIFs: []GIF{}, By: "KLIPY"}
	for _, item := range said.Data.Data {
		small, ok := first(item.File, smallBytes, [2]string{"sm", "webp"}, [2]string{"sm", "gif"}, [2]string{"xs", "webp"}, [2]string{"xs", "gif"})
		whole, also := first(item.File, s.limits.PictureBytes, [2]string{"hd", "gif"}, [2]string{"md", "gif"}, [2]string{"sm", "gif"})
		if ok && also {
			answer.GIFs = append(answer.GIFs, GIF{Words: clean(item.Title, 100), Small: small, Whole: whole})
		}
	}
	if said.Data.HasNext && page < maxGIFPage {
		next := strconv.Itoa(page + 1)
		answer.Next = &next
	}
	writeJSON(w, http.StatusOK, answer)
	return nil
}

// address is where KLIPY answers: what people like now, or a search.
func (g *GIFs) address(words string, page int) *url.URL {
	what := "trending"
	values := url.Values{
		"page":           {strconv.Itoa(page)},
		"per_page":       {strconv.Itoa(gifsAtOnce)},
		"content_filter": {"medium"},
		"format_filter":  {"gif,webp"},
	}
	if words != "" {
		what = "search"
		values.Set("q", words)
	}
	at := g.base.JoinPath(url.PathEscape(g.key), "gifs", what)
	at.RawQuery = values.Encode()
	return at
}

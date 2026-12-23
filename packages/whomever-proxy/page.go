package main

import (
	"io"
	"net/url"
	"strconv"
	"strings"
	"unicode"

	"golang.org/x/net/html"
	"golang.org/x/net/html/charset"
)

const (
	maxTitle       = 300
	maxDescription = 1000
	maxSiteName    = 100
)

// Preview is what a page says about itself. Every word in it is the site's own.
type Preview struct {
	URL         string   `json:"url"`
	Title       string   `json:"title,omitempty"`
	Description string   `json:"description,omitempty"`
	SiteName    string   `json:"site_name,omitempty"`
	Picture     *Picture `json:"picture,omitempty"`
}

// Picture is the page's own picture: its address, and the size it claims.
type Picture struct {
	URL    string `json:"url"`
	Width  int    `json:"width,omitempty"`
	Height int    `json:"height,omitempty"`
}

// Where each part comes from, best first. "title" is the <title> element,
// "link:image_src" the old <link rel="image_src">.
var (
	titleKeys       = []string{"og:title", "twitter:title", "title"}
	descriptionKeys = []string{"og:description", "twitter:description", "description"}
	siteNameKeys    = []string{"og:site_name", "application-name"}
	pictureKeys     = []string{"og:image:secure_url", "og:image", "og:image:url", "twitter:image", "twitter:image:src", "link:image_src"}
)

// readPage reads a page up to its end, a read error, or the start of its body
// once it has a title: whatever was found until then counts.
func readPage(body io.Reader, contentType string, from *url.URL) Preview {
	preview := Preview{URL: from.String(), SiteName: siteOf(from)}
	text, err := charset.NewReader(body, contentType)
	if err != nil {
		return preview
	}
	found := collect(html.NewTokenizer(text))
	first := func(keys []string, limit int) string {
		for _, key := range keys {
			if value := clean(found[key], limit); value != "" {
				return value
			}
		}
		return ""
	}
	preview.Title = first(titleKeys, maxTitle)
	preview.Description = first(descriptionKeys, maxDescription)
	if name := first(siteNameKeys, maxSiteName); name != "" {
		preview.SiteName = name
	}
	for _, key := range pictureKeys {
		if address, err := webAddress(strings.TrimSpace(found[key]), from); err == nil {
			preview.Picture = &Picture{
				URL:    address.String(),
				Width:  size(found["og:image:width"]),
				Height: size(found["og:image:height"]),
			}
			break
		}
	}
	return preview
}

// collect keeps the first value of every meta tag, the title and image_src.
func collect(page *html.Tokenizer) map[string]string {
	found := map[string]string{}
	keep := func(key, value string) {
		if _, seen := found[key]; !seen && len(found) < 200 && strings.TrimSpace(value) != "" {
			found[key] = value
		}
	}
	for {
		kind := page.Next()
		if kind == html.ErrorToken {
			return found
		}
		if kind != html.StartTagToken && kind != html.SelfClosingTagToken {
			continue
		}
		tag := page.Token()
		attribute := func(name string) string {
			for _, a := range tag.Attr {
				if a.Key == name {
					return a.Val
				}
			}
			return ""
		}
		switch tag.Data {
		case "title":
			if page.Next() == html.TextToken {
				keep("title", page.Token().Data)
			}
		case "meta":
			for _, name := range []string{attribute("property"), attribute("name")} {
				if name != "" {
					keep(strings.ToLower(strings.TrimSpace(name)), attribute("content"))
				}
			}
		case "link":
			if strings.EqualFold(attribute("rel"), "image_src") {
				keep("link:image_src", attribute("href"))
			}
		case "body":
			// Some sites put these tags in the body; read on when nothing came.
			if found["og:title"] != "" || found["title"] != "" {
				return found
			}
		}
	}
}

func siteOf(address *url.URL) string {
	return clean(strings.TrimPrefix(address.Hostname(), "www."), maxSiteName)
}

func size(text string) int {
	n, err := strconv.Atoi(strings.TrimSpace(text))
	if err != nil || n < 1 || n > 20000 {
		return 0
	}
	return n
}

// clean makes a site's words safe to show on one line: no control characters,
// nothing invisible that reorders or hides text, a limited length.
func clean(text string, limit int) string {
	text = strings.Map(func(r rune) rune {
		switch {
		case unicode.IsSpace(r), unicode.IsControl(r):
			return ' '
		case r == '\u200c', r == '\u200d': // joiners, which scripts and emoji need
			return r
		case r == unicode.ReplacementChar, unicode.In(r, unicode.Cf, unicode.Co):
			return -1
		}
		return r
	}, text)
	runes := []rune(strings.Join(strings.Fields(text), " "))
	if len(runes) > limit {
		return strings.TrimSpace(string(runes[:limit-1])) + "…"
	}
	return string(runes)
}

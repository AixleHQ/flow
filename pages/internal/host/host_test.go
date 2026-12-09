package host

import "testing"

func TestParse(t *testing.T) {
	prod := NewDomain("aixle.page")
	dev := NewDomain("pages.localhost:4006")
	for name, tc := range map[string]struct {
		domain Domain
		host   string
		want   Target
		ok     bool
	}{
		"shell":                  {prod, "abcdefghij.aixle.page", Target{"abcdefghij", Shell}, true},
		"canvas":                 {prod, "abcdefghij-c.aixle.page", Target{"abcdefghij", Canvas}, true},
		"app":                    {prod, "abcdefghij-app.aixle.page", Target{"abcdefghij", App}, true},
		"upper case":             {prod, "ABCDEFGHIJ-C.Aixle.Page", Target{"abcdefghij", Canvas}, true},
		"port ignored":           {prod, "abcdefghij.aixle.page:443", Target{"abcdefghij", Shell}, true},
		"trailing dot":           {prod, "abcdefghij.aixle.page.", Target{"abcdefghij", Shell}, true},
		"32 characters":          {prod, "0123456789abcdef0123456789abcdef.aixle.page", Target{"0123456789abcdef0123456789abcdef", Shell}, true},
		"dev with port":          {dev, "abcdefghij.pages.localhost:4006", Target{"abcdefghij", Shell}, true},
		"dev canvas":             {dev, "abcdefghij-c.pages.localhost:4006", Target{"abcdefghij", Canvas}, true},
		"dev without port":       {dev, "abcdefghij.pages.localhost", Target{}, false},
		"dev other port":         {dev, "abcdefghij.pages.localhost:4000", Target{}, false},
		"apex":                   {prod, "aixle.page", Target{}, false},
		"too short":              {prod, "abc.aixle.page", Target{}, false},
		"too long":               {prod, "0123456789abcdef0123456789abcdef0.aixle.page", Target{}, false},
		"nested":                 {prod, "x.abcdefghij.aixle.page", Target{}, false},
		"other domain":           {prod, "abcdefghij.evil.page", Target{}, false},
		"suffix trick":           {prod, "abcdefghij.notaixle.page", Target{}, false},
		"unknown suffix":         {prod, "abcdefghij-x.aixle.page", Target{}, false},
		"hyphen in id":           {prod, "abcde-fghij.aixle.page", Target{}, false},
		"underscore":             {prod, "abcde_fghij.aixle.page", Target{}, false},
		"empty":                  {prod, "", Target{}, false},
		"canvas of an app label": {prod, "abcdefghij-app-c.aixle.page", Target{}, false},
	} {
		t.Run(name, func(t *testing.T) {
			got, ok := tc.domain.Parse(tc.host)
			if ok != tc.ok || got != tc.want {
				t.Fatalf("Parse(%q) = %+v, %v; want %+v, %v", tc.host, got, ok, tc.want, tc.ok)
			}
		})
	}
}

func TestOrigins(t *testing.T) {
	d := NewDomain("pages.localhost:4006")
	if got := d.Origin("http", Target{"abcdefghij", Canvas}); got != "http://abcdefghij-c.pages.localhost:4006" {
		t.Fatal(got)
	}
	if got := NewDomain("aixle.page").Origin("https", Target{"abcdefghij", App}); got != "https://abcdefghij-app.aixle.page" {
		t.Fatal(got)
	}
}

// Package host maps a request's Host header to a page and the origin it asks for
// (docs/design/interactive-pages.md §6.1): `<id>.<domain>` is the page's shell,
// `<id>-c.<domain>` its canvas, `<id>-app.<domain>` its live app.
package host

import (
	"net"
	"regexp"
	"strings"
)

// Kind is the origin a host names.
type Kind int

const (
	Shell Kind = iota + 1
	Canvas
	App
)

func (k Kind) String() string {
	switch k {
	case Shell:
		return "shell"
	case Canvas:
		return "canvas"
	case App:
		return "app"
	}
	return "unknown"
}

// Target is a page and one of its origins.
type Target struct {
	ID   string
	Kind Kind
}

var pageID = regexp.MustCompile(`^[a-z0-9]{10,32}$`)

// ValidID says whether id has the shape of a page's public id.
func ValidID(id string) bool { return pageID.MatchString(id) }

// Domain is the pages domain, as PAGES_DOMAIN has it.
type Domain struct {
	name string // without the port
	port string // "" when the domain has none
	full string
}

// NewDomain returns the Domain of d (`aixle.page`, `pages.localhost:4006`).
func NewDomain(d string) Domain {
	d = strings.ToLower(d)
	name, port, err := net.SplitHostPort(d)
	if err != nil {
		name, port = d, ""
	}
	return Domain{name: name, port: port, full: d}
}

// String is the domain with its port, as it appears in the pages' URLs.
func (d Domain) String() string { return d.full }

// Origin is the origin of target, `<scheme>://<host>`.
func (d Domain) Origin(scheme string, t Target) string {
	return scheme + "://" + d.Host(t)
}

// Host is the host of target, with the domain's port.
func (d Domain) Host(t Target) string {
	label := t.ID
	switch t.Kind {
	case Canvas:
		label += "-c"
	case App:
		label += "-app"
	}
	return label + "." + d.full
}

// Parse reads a Host header. Case is ignored. When the domain has a port the header
// must carry the same one; when it has none, a port on the header is ignored (a proxy
// may add `:443`).
func (d Domain) Parse(hostHeader string) (Target, bool) {
	h := strings.ToLower(strings.TrimSpace(hostHeader))
	name, port, err := net.SplitHostPort(h)
	if err != nil {
		name, port = h, ""
	}
	if d.port != "" && port != d.port {
		return Target{}, false
	}
	name = strings.TrimSuffix(name, ".")
	label, ok := strings.CutSuffix(name, "."+d.name)
	if !ok || strings.Contains(label, ".") {
		return Target{}, false
	}
	t := Target{ID: label, Kind: Shell}
	if id, ok := strings.CutSuffix(label, "-app"); ok {
		t = Target{ID: id, Kind: App}
	} else if id, ok := strings.CutSuffix(label, "-c"); ok {
		t = Target{ID: id, Kind: Canvas}
	}
	if !ValidID(t.ID) {
		return Target{}, false
	}
	return t, true
}

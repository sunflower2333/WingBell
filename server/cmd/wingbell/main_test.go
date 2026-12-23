package main

import "testing"

func TestCheckBaseURL(t *testing.T) {
	for _, raw := range []string{
		"https://example.org", "https://example.org/",
		"https://example.org:4443/wb/", "https://example.org/team-1/push_api/",
	} {
		if err := checkBaseURL(raw); err != nil {
			t.Errorf("%q: %v", raw, err)
		}
	}
	for _, raw := range []string{
		"http://example.org/wb/", "https://user@example.org/", "https:///wb/",
		"https://example.org/mcp", "https://example.org/wb/?", "https://example.org/wb/#x",
		"https://example.org/wb/../", "https://example.org//", "https://example.org/wb%2f/",
	} {
		if checkBaseURL(raw) == nil {
			t.Errorf("accepted %q", raw)
		}
	}
}

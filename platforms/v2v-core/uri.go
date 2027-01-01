package main

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/url"
	"strconv"
	"strings"
)

func newUUID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return fmt.Sprintf("%s-%s-%s-%s-%s",
		hex.EncodeToString(b[0:4]),
		hex.EncodeToString(b[4:6]),
		hex.EncodeToString(b[6:8]),
		hex.EncodeToString(b[8:10]),
		hex.EncodeToString(b[10:16]),
	)
}

func decodeBase64Flexible(s string) (string, bool) {
	cleaned := strings.TrimSpace(s)
	cleaned = strings.ReplaceAll(cleaned, "-", "+")
	cleaned = strings.ReplaceAll(cleaned, "_", "/")
	if rem := len(cleaned) % 4; rem > 0 {
		cleaned += strings.Repeat("=", 4-rem)
	}
	data, err := base64.StdEncoding.DecodeString(cleaned)
	if err != nil {
		return "", false
	}
	return string(data), true
}

func ParseManyURIs(input, groupID string) []VPNServerConfig {
	if groupID == "" {
		groupID = "local"
	}
	trimmed := strings.TrimSpace(input)
	if trimmed == "" {
		return nil
	}
	var out []VPNServerConfig
	lines := strings.FieldsFunc(trimmed, func(r rune) bool {
		return r == '\n' || r == '\r'
	})
	for _, rawLine := range lines {
		line := strings.TrimSpace(rawLine)
		if line == "" {
			continue
		}
		if srv, ok := ParseURI(line, groupID); ok {
			out = append(out, srv)
		}
	}
	if len(out) == 0 && !strings.Contains(trimmed, "://") {
		if decoded, ok := decodeBase64Flexible(trimmed); ok && strings.Contains(decoded, "://") {
			return ParseManyURIs(decoded, groupID)
		}
	}
	return out
}

func ParseURI(raw, groupID string) (VPNServerConfig, bool) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return VPNServerConfig{}, false
	}
	lower := strings.ToLower(trimmed)
	rawCopy := trimmed
	base := VPNServerConfig{
		ID:       newUUID(),
		GroupID:  groupID,
		Security: "none",
		Method:   "aes-256-gcm",
		RawURI:   &rawCopy,
	}

	switch {
	case strings.HasPrefix(lower, "vmess://"):
		decoded, ok := decodeBase64Flexible(trimmed[len("vmess://"):])
		if !ok {
			return VPNServerConfig{}, false
		}
		var m map[string]any
		if err := json.Unmarshal([]byte(decoded), &m); err != nil {
			return VPNServerConfig{}, false
		}
		str := func(k string) string {
			if v, ok := m[k]; ok && v != nil {
				return fmt.Sprint(v)
			}
			return ""
		}
		addr := str("add")
		if addr == "" {
			return VPNServerConfig{}, false
		}
		port, _ := strconv.Atoi(str("port"))
		if port <= 0 {
			port = 443
		}
		base.Proto = "VMESS"
		base.Address = addr
		base.Port = port
		base.Secret = str("id")
		base.Remarks = str("ps")
		base.Method = str("scy")
		if base.Method == "" {
			base.Method = "auto"
		}
		base.Transport = str("net")
		if base.Transport == "" {
			base.Transport = "tcp"
		}
		base.WSHost = str("host")
		base.Path = str("path")
		base.SNI = str("sni")
		if strings.EqualFold(str("tls"), "tls") {
			base.Security = "tls"
		}
		return base, true

	case strings.HasPrefix(lower, "vless://"),
		strings.HasPrefix(lower, "trojan://"),
		strings.HasPrefix(lower, "hysteria2://"),
		strings.HasPrefix(lower, "hy2://"),
		strings.HasPrefix(lower, "ssh://"),
		strings.HasPrefix(lower, "socks://"),
		strings.HasPrefix(lower, "socks5://"),
		strings.HasPrefix(lower, "http://"),
		strings.HasPrefix(lower, "https://"):
		u, err := url.Parse(trimmed)
		if err != nil || u.Hostname() == "" {
			return VPNServerConfig{}, false
		}
		q := u.Query()
		scheme := strings.ToLower(u.Scheme)
		switch scheme {
		case "vless":
			base.Proto = "VLESS"
			base.Port = 443
		case "trojan":
			base.Proto = "TROJAN"
			base.Port = 443
		case "hysteria2", "hy2":
			base.Proto = "HYSTERIA2"
			base.Port = 443
			base.Security = "tls"
		case "ssh":
			base.Proto = "SSH"
			base.Port = 22
		case "socks", "socks5":
			base.Proto = "SOCKS"
			base.Port = 1080
		case "http", "https":
			base.Proto = "HTTP"
			base.Port = 8080
			if scheme == "https" {
				base.Security = "tls"
				base.Port = 443
			}
		}
		base.Address = u.Hostname()
		if p, err := strconv.Atoi(u.Port()); err == nil && p > 0 {
			base.Port = p
		}
		if u.User != nil {
			user := u.User.Username()
			pass, hasPass := u.User.Password()
			if base.Proto == "SSH" || base.Proto == "SOCKS" || base.Proto == "HTTP" {
				base.Username = user
				if hasPass {
					base.Secret = pass
				}
			} else {
				base.Secret = user
			}
		}
		if u.Fragment != "" {
			if rem, err := url.QueryUnescape(u.Fragment); err == nil {
				base.Remarks = rem
			} else {
				base.Remarks = u.Fragment
			}
		}
		if sec := q.Get("security"); sec != "" {
			base.Security = strings.ToLower(sec)
		}
		if t := q.Get("type"); t != "" {
			base.Transport = strings.ToLower(t)
		} else {
			base.Transport = "tcp"
		}
		base.SNI = q.Get("sni")
		base.WSHost = q.Get("host")
		base.Path = q.Get("path")
		if base.Path == "" {
			base.Path = q.Get("serviceName")
		}
		base.Flow = q.Get("flow")
		if q.Get("allowInsecure") == "1" || q.Get("insecure") == "1" || strings.EqualFold(q.Get("allowInsecure"), "true") {
			base.AllowInsecure = true
		}
		return base, true

	case strings.HasPrefix(lower, "ss://"):
		body := trimmed[len("ss://"):]
		if hashIdx := strings.Index(body, "#"); hashIdx >= 0 {
			frag := body[hashIdx+1:]
			if rem, err := url.QueryUnescape(frag); err == nil {
				base.Remarks = rem
			} else {
				base.Remarks = frag
			}
			body = body[:hashIdx]
		}
		atIdx := strings.LastIndex(body, "@")
		if atIdx < 0 {
			if dec, ok := decodeBase64Flexible(body); ok {
				body = dec
				atIdx = strings.LastIndex(body, "@")
			}
		}
		if atIdx < 0 {
			return VPNServerConfig{}, false
		}
		credPart := body[:atIdx]
		hostPort := body[atIdx+1:]
		if !strings.Contains(credPart, ":") {
			if dec, ok := decodeBase64Flexible(credPart); ok {
				credPart = dec
			}
		}
		colon := strings.Index(credPart, ":")
		if colon < 0 {
			return VPNServerConfig{}, false
		}
		base.Proto = "SHADOWSOCKS"
		base.Method = credPart[:colon]
		base.Secret = credPart[colon+1:]
		if hp := strings.LastIndex(hostPort, ":"); hp >= 0 {
			base.Address = strings.Trim(hostPort[:hp], "[]")
			if p, err := strconv.Atoi(hostPort[hp+1:]); err == nil && p > 0 {
				base.Port = p
			} else {
				base.Port = 8388
			}
		} else {
			base.Address = hostPort
			base.Port = 8388
		}
		return base, base.Address != ""
	}
	return VPNServerConfig{}, false
}

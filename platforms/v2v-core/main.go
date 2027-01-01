package main

import (
	"embed"
	"encoding/json"
	"fmt"
	"io/fs"
	"net/http"
	"os"
	"os/exec"
	"runtime"
	"strings"
)

//go:embed ui/*
var embeddedUI embed.FS

func main() {
	cmd := "ui"
	if len(os.Args) > 1 {
		cmd = strings.ToLower(os.Args[1])
	}

	if cmd == "version" || cmd == "--version" || cmd == "-v" {
		fmt.Printf("v2v %s (%s/%s)\n", AppVersion, runtime.GOOS, runtime.GOARCH)
		return
	}

	mgr, err := NewManager()
	if err != nil {
		fmt.Fprintf(os.Stderr, "v2v init error: %v\n", err)
		os.Exit(1)
	}

	switch cmd {
	case "status":
		enc := json.NewEncoder(os.Stdout)
		enc.SetIndent("", "  ")
		_ = enc.Encode(mgr.Snapshot())

	case "check":
		snap := mgr.Snapshot()
		conflicts := snap["conflicts"].([]VPNRoutingConflict)
		if len(conflicts) == 0 {
			fmt.Println("No routing conflicts detected.")
			return
		}
		for _, c := range conflicts {
			fmt.Printf("[%s] %s — %s\n", strings.ToUpper(c.Severity), c.Title, c.Detail)
		}

	case "export-singbox":
		data, err := mgr.ExportSingBoxJSON()
		if err != nil {
			fmt.Fprintf(os.Stderr, "error: %v\n", err)
			os.Exit(1)
		}
		fmt.Println(string(data))

	case "import":
		if len(os.Args) < 3 {
			fmt.Fprintln(os.Stderr, "usage: v2v import '<uri-list>'")
			os.Exit(1)
		}
		n, err := mgr.ImportURIs(os.Args[2])
		if err != nil {
			fmt.Fprintf(os.Stderr, "error: %v\n", err)
			os.Exit(1)
		}
		fmt.Printf("Imported %d server(s).\n", n)

	case "up":
		if len(os.Args) < 3 {
			fmt.Fprintln(os.Stderr, "usage: v2v up <server-id> [parent-server-id]")
			os.Exit(1)
		}
		up := VPNUpstream{Kind: "system"}
		if len(os.Args) >= 4 && os.Args[3] != "" {
			up = VPNUpstream{Kind: "vpn", ServerID: os.Args[3]}
		}
		if err := mgr.Connect(os.Args[2], up); err != nil {
			fmt.Fprintf(os.Stderr, "error: %v\n", err)
			os.Exit(1)
		}
		fmt.Println("Connected.")

	case "down":
		if len(os.Args) >= 3 {
			if err := mgr.Disconnect(os.Args[2]); err != nil {
				fmt.Fprintf(os.Stderr, "error: %v\n", err)
				os.Exit(1)
			}
		} else {
			mgr.DisconnectAll()
		}
		fmt.Println("Disconnected.")

	case "ui", "serve", "--ui":
		addr := "127.0.0.1:41920"
		if len(os.Args) >= 3 && strings.Contains(os.Args[2], ":") {
			addr = os.Args[2]
		}
		startUIServer(mgr, addr, cmd != "serve")

	default:
		fmt.Println(`v2v — Cross-platform Multi-VPN Manager (synced with macOS v2v)
Commands:
  v2v ui [addr]                      Launch local dark UI (default 127.0.0.1:41920)
  v2v serve [addr]                   Run HTTP control API without opening browser
  v2v status                         Show servers, groups, active tunnels, conflicts
  v2v check                          Run Routing Check conflict detector
  v2v import '<vless://...>'         Import VPN URIs into store.json
  v2v up <server-id> [parent-id]     Connect VPN (optionally chained via parent)
  v2v down [server-id]               Disconnect one or all VPNs
  v2v export-singbox                 Print generated sing-box JSON config
  v2v version                        Show build version`)
	}
}

func startUIServer(mgr *Manager, addr string, openBrowser bool) {
	mux := http.NewServeMux()
	uiFS, _ := fs.Sub(embeddedUI, "ui")
	mux.Handle("/", http.FileServer(http.FS(uiFS)))

	writeJSON := func(w http.ResponseWriter, code int, v any) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(code)
		_ = json.NewEncoder(w).Encode(v)
	}

	mux.HandleFunc("/api/state", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, mgr.Snapshot())
	})
	mux.HandleFunc("/api/connect", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			ServerID string      `json:"serverID"`
			Upstream VPNUpstream `json:"upstream"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		if err := mgr.Connect(req.ServerID, req.Upstream); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, mgr.Snapshot())
	})
	mux.HandleFunc("/api/disconnect", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			ServerID string `json:"serverID"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		if req.ServerID == "" {
			mgr.DisconnectAll()
		} else if err := mgr.Disconnect(req.ServerID); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, mgr.Snapshot())
	})
	mux.HandleFunc("/api/default-group", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			GroupID string `json:"groupID"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		if err := mgr.SetDefaultGroup(req.GroupID); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, mgr.Snapshot())
	})
	mux.HandleFunc("/api/server-group", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			ServerID string `json:"serverID"`
			GroupID  string `json:"groupID"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		if err := mgr.SetServerGroup(req.ServerID, req.GroupID); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, mgr.Snapshot())
	})
	mux.HandleFunc("/api/groups", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Name     string `json:"name"`
			ColorHex string `json:"colorHex"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		if err := mgr.CreateGroup(req.Name, req.ColorHex); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, mgr.Snapshot())
	})
	mux.HandleFunc("/api/rules", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			GroupID string `json:"groupID"`
			Target  string `json:"target"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		if err := mgr.AddRule(req.GroupID, req.Target); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, mgr.Snapshot())
	})
	mux.HandleFunc("/api/import", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Text string `json:"text"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		if _, err := mgr.ImportURIs(req.Text); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, mgr.Snapshot())
	})

	url := "http://" + addr
	fmt.Printf("v2v %s (%s/%s) running at %s\n", AppVersion, runtime.GOOS, runtime.GOARCH, url)
	if openBrowser {
		go openURL(url)
	}
	if err := http.ListenAndServe(addr, mux); err != nil {
		fmt.Fprintf(os.Stderr, "server error: %v\n", err)
		os.Exit(1)
	}
}

func openURL(url string) {
	switch runtime.GOOS {
	case "darwin":
		_ = exec.Command("open", url).Start()
	case "windows":
		_ = exec.Command("rundll32", "url.dll,FileProtocolHandler", url).Start()
	default:
		_ = exec.Command("xdg-open", url).Start()
	}
}

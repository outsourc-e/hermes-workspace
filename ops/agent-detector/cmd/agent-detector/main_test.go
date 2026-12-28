package main

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
)

func envFrom(m map[string]string) func(string) string {
	return func(k string) string { return m[k] }
}

const headlessSignals = `{"user_agent":"HeadlessChrome/124","tool_call_count":6,"has_system_prompt":true,"tool_choice":"required","message_count":1}`

func TestRunObserveStampsWouldBlock(t *testing.T) {
	var out, errBuf bytes.Buffer
	rc := run(nil, envFrom(map[string]string{"AGENT_DETECTOR_BLOCK_MODE": "observe"}), strings.NewReader(headlessSignals), &out, &errBuf)
	if rc != 0 {
		t.Fatalf("rc=%d stderr=%s", rc, errBuf.String())
	}
	var got map[string]any
	if err := json.Unmarshal(out.Bytes(), &got); err != nil {
		t.Fatalf("output not JSON: %v (%q)", err, out.String())
	}
	if got["blocked"] != false || got["would_block"] != true || got["verdict"] != "agent" {
		t.Fatalf("unexpected result: %v", got)
	}
}

func TestRunBlockExits2(t *testing.T) {
	var out, errBuf bytes.Buffer
	rc := run(nil, envFrom(map[string]string{"AGENT_DETECTOR_BLOCK_MODE": "block", "AGENT_DETECTOR_THRESHOLD": "0.5"}), strings.NewReader(headlessSignals), &out, &errBuf)
	if rc != 2 {
		t.Fatalf("rc=%d want 2, out=%s err=%s", rc, out.String(), errBuf.String())
	}
}

func TestRunRejectsBadConfig(t *testing.T) {
	var out, errBuf bytes.Buffer
	rc := run(nil, envFrom(map[string]string{"AGENT_DETECTOR_BLOCK_MODE": "nope"}), strings.NewReader(headlessSignals), &out, &errBuf)
	if rc != 1 || errBuf.Len() == 0 {
		t.Fatalf("rc=%d want 1 with error, err=%q", rc, errBuf.String())
	}
}

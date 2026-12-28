package agentdetector

import (
	"strings"
	"time"

	"github.com/maximhq/bifrost/core/schemas"
)

// Signals are the small, fixed-size features extracted on the hot path.
// Never store stream payloads here — only scalars/IDs (AGENTS.md:115).
type Signals struct {
	UserAgent       string                `json:"user_agent,omitempty"`
	VirtualKeyID    string                `json:"virtual_key_id,omitempty"`
	Model           string                `json:"model,omitempty"`
	Provider        schemas.ModelProvider `json:"provider,omitempty"`
	ToolChoice      string                `json:"tool_choice,omitempty"`
	Temperature     *float64              `json:"temperature,omitempty"`
	HasSystemPrompt bool                  `json:"has_system_prompt,omitempty"`
	MessageCount    int                   `json:"message_count,omitempty"`
	MCPClientCount  int                   `json:"mcp_client_count,omitempty"`
	ToolCallCount   int                   `json:"tool_call_count,omitempty"`
	RequestID       string                `json:"request_id,omitempty"`
	ObservedAt      time.Time             `json:"observed_at,omitempty"`
}

// Verdict is the scored outcome attached to BifrostContext after PostLLMHook.
type Verdict string

const (
	VerdictHuman     Verdict = "human"
	VerdictAgent     Verdict = "agent"
	VerdictUncertain Verdict = "uncertain"
)

// Context keys for this plugin only — not in reservedKeys map (core/schemas/context.go:19),
// so SetValue is safe after BlockRestrictedWrites.
const (
	ctxKeySignals          schemas.BifrostContextKey = "agent-detector:signals"
	ctxKeyScore            schemas.BifrostContextKey = "agent-detector:score"
	ctxKeyVerdict          schemas.BifrostContextKey = "agent-detector:verdict"
	ctxKeyBlocked          schemas.BifrostContextKey = "agent-detector:blocked"
	ctxKeyForcedMode       schemas.BifrostContextKey = "agent-detector:forced_mode"
	ctxKeyWouldBlock       schemas.BifrostContextKey = "agent-detector:would_block"
	ctxKeyPreScore         schemas.BifrostContextKey = "agent-detector:pre_score"
	ctxKeyOriginalStatus   schemas.BifrostContextKey = "agent-detector:orig_status"
)

// extractSignals builds Signals from HTTP + BifrostContext (cheap, runs in HTTPTransportPreHook/PreLLMHook).
func extractSignalsHTTP(req *schemas.HTTPRequest, ctx *schemas.BifrostContext) Signals {
	s := Signals{ObservedAt: time.Now()}
	if req != nil {
		s.UserAgent = req.CaseInsensitiveHeaderLookup("user-agent")
		// Normalize UA for rules
		s.UserAgent = strings.TrimSpace(s.UserAgent)
	}
	if ctx != nil {
		if v, _ := ctx.Value(schemas.BifrostContextKeyRequestID).(string); v != "" {
			s.RequestID = v
		}
		if v, _ := ctx.Value(schemas.BifrostContextKeyGovernanceVirtualKeyID).(string); v != "" {
			s.VirtualKeyID = v
		} else if v, _ := ctx.Value(schemas.BifrostContextKeyVirtualKey).(string); v != "" {
			s.VirtualKeyID = v
		}
	}
	return s
}

func enrichSignalsFromRequest(s *Signals, req *schemas.BifrostRequest) {
	if req == nil || s == nil {
		return
	}
	s.Provider, s.Model, _ = req.GetRequestFields()
	// Chat messages + params
	if cr := req.ChatRequest; cr != nil {
		s.MessageCount = len(cr.Input)
		for _, m := range cr.Input {
			if m.Role == schemas.ChatMessageRoleSystem && m.Content != nil {
				s.HasSystemPrompt = true
				break
			}
		}
		if cr.Params != nil {
			s.Temperature = cr.Params.Temperature
			s.ToolChoice = toolChoiceString(cr.Params.ToolChoice)
			s.ToolCallCount = len(cr.Params.Tools)
		}
	}
	// MCP clients count if present on context is added by caller after extract
}

// toolChoiceString flattens ChatToolChoice ("auto", "required", or the struct type).
func toolChoiceString(tc *schemas.ChatToolChoice) string {
	if tc == nil {
		return ""
	}
	if tc.ChatToolChoiceStr != nil {
		return *tc.ChatToolChoiceStr
	}
	if tc.ChatToolChoiceStruct != nil {
		return string(tc.ChatToolChoiceStruct.Type)
	}
	return ""
}

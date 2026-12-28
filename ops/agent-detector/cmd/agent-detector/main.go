// Command agent-detector scores one request's Signals JSON with the plugin's
// pure rule scorer — the same scorer the Bifrost plugin runs — so the detector
// can be run and tuned without a Bifrost gateway.
//
// Config comes from AGENT_DETECTOR_* env vars (validated by Config.UnmarshalJSON):
//
//	AGENT_DETECTOR_BLOCK_MODE=observe|block   (default observe)
//	AGENT_DETECTOR_THRESHOLD=0.75
//	AGENT_DETECTOR_PRE_THRESHOLD=0.95
//	AGENT_DETECTOR_SAMPLING_RATE=1.0
//	AGENT_DETECTOR_BLOCK_RESPONSE_CODE=403
//	AGENT_DETECTOR_BLOCK_MESSAGE=...
//
// Reads Signals JSON from stdin (or a file argument, "-" = stdin) and prints one
// JSON result line. Exit 0 = not blocked, 2 = blocked, 1 = bad config/input.
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strconv"

	agentdetector "github.com/maximhq/bifrost/plugins/agent-detector"
)

func main() {
	os.Exit(run(os.Args[1:], os.Getenv, os.Stdin, os.Stdout, os.Stderr))
}

func run(args []string, getenv func(string) string, stdin io.Reader, stdout, stderr io.Writer) int {
	cfg, err := configFromEnv(getenv)
	if err != nil {
		fmt.Fprintln(stderr, "agent-detector:", err)
		return 1
	}

	src := stdin
	if len(args) > 0 && args[0] != "-" {
		f, err := os.Open(args[0])
		if err != nil {
			fmt.Fprintln(stderr, "agent-detector:", err)
			return 1
		}
		defer f.Close()
		src = f
	}

	var sig agentdetector.Signals
	if err := json.NewDecoder(src).Decode(&sig); err != nil {
		fmt.Fprintln(stderr, "agent-detector: bad signals JSON:", err)
		return 1
	}

	scorer := &agentdetector.Scorer{}
	score, verdict := scorer.Score(sig, false, nil)
	over := verdict == agentdetector.VerdictAgent && score >= cfg.Threshold
	blocked := cfg.BlockMode == agentdetector.BlockModeBlock && over

	if err := json.NewEncoder(stdout).Encode(map[string]any{
		"score":       score,
		"verdict":     verdict,
		"pre_score":   scorer.PreScore(sig),
		"mode":        cfg.BlockMode,
		"blocked":     blocked,
		"would_block": cfg.BlockMode == agentdetector.BlockModeObserve && over,
	}); err != nil {
		fmt.Fprintln(stderr, "agent-detector:", err)
		return 1
	}
	if blocked {
		return 2
	}
	return 0
}

// configFromEnv builds the plugin Config from AGENT_DETECTOR_* env vars so the
// same validation (Config.UnmarshalJSON) applies as in the Bifrost plugin.
func configFromEnv(getenv func(string) string) (agentdetector.Config, error) {
	raw := map[string]any{}
	for env, key := range map[string]string{
		"AGENT_DETECTOR_BLOCK_MODE":    "block_mode",
		"AGENT_DETECTOR_BLOCK_MESSAGE": "block_message",
	} {
		if v := getenv(env); v != "" {
			raw[key] = v
		}
	}
	for env, key := range map[string]string{
		"AGENT_DETECTOR_THRESHOLD":     "threshold",
		"AGENT_DETECTOR_PRE_THRESHOLD": "pre_threshold",
		"AGENT_DETECTOR_SAMPLING_RATE": "sampling_rate",
	} {
		if v := getenv(env); v != "" {
			f, err := strconv.ParseFloat(v, 64)
			if err != nil {
				return agentdetector.Config{}, fmt.Errorf("%s: %w", env, err)
			}
			raw[key] = f
		}
	}
	if v := getenv("AGENT_DETECTOR_BLOCK_RESPONSE_CODE"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil {
			return agentdetector.Config{}, fmt.Errorf("AGENT_DETECTOR_BLOCK_RESPONSE_CODE: %w", err)
		}
		raw["block_response_code"] = n
	}
	b, err := json.Marshal(raw)
	if err != nil {
		return agentdetector.Config{}, err
	}
	var cfg agentdetector.Config
	if err := cfg.UnmarshalJSON(b); err != nil {
		return agentdetector.Config{}, err
	}
	return cfg, nil
}

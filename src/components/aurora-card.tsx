'use client'

import { useCallback, useEffect, useRef, useState } from 'react'

// One-time "We've moved to Aurora" card. It makes no network request beyond
// the agent images shipped in public/aurora, and records nothing except a
// single localStorage flag so it never comes back after it is closed or the
// link is opened.
//
// Hermes Workspace is not shut down: the card says so. Keep that line.
export const AURORA_URL = 'https://getaurora.app'
export const AURORA_CARD_DISMISSED_KEY = 'hermes-aurora-card-dismissed'

// Headline: swap `moved` for `meet` on the AURORA_CARD_HEADLINE line below
// for the softer wording.
export const AURORA_CARD_HEADLINES = {
  moved: "We've moved to Aurora",
  meet: 'Meet Aurora, what we built next',
} as const
export const AURORA_CARD_HEADLINE: string = AURORA_CARD_HEADLINES.moved

// Aurora's own agent faces, from getaurora.app/art (see public/aurora).
const AGENTS = [
  { file: 'fox', size: 'sm' },
  { file: 'owl', size: 'md' },
  { file: 'aurora', size: 'lg' },
  { file: 'crystal', size: 'md' },
  { file: 'phoenix', size: 'sm' },
] as const

export function isAuroraCardDismissed(): boolean {
  try {
    return localStorage.getItem(AURORA_CARD_DISMISSED_KEY) === '1'
  } catch {
    // Storage unavailable (private mode, blocked): stay quiet rather than
    // show a card that could never be dismissed for good.
    return true
  }
}

export function rememberAuroraCardDismissed(): void {
  try {
    localStorage.setItem(AURORA_CARD_DISMISSED_KEY, '1')
  } catch {
    // ignore
  }
}

// Aurora's palette (getaurora.app): warm paper and navy in light themes,
// near-black with aqua and violet in dark ones. Light themes in this app are
// the ones whose data-theme ends in "-light".
const CARD_CSS = `
.aurora-card-scrim{position:fixed;inset:0;z-index:9990;display:flex;align-items:center;justify-content:center;padding:16px;background:rgb(3 4 9 / .62);-webkit-backdrop-filter:blur(3px);backdrop-filter:blur(3px);animation:aurora-card-fade .2s ease-out both}
.aurora-card{--ac-bg:#0c0e16;--ac-ink:#f4f1e8;--ac-mute:#9da2b3;--ac-line:#343a4d;--ac-btn:#f4efe3;--ac-btn-ink:#14131a;--ac-focus:#5fe7df;--ac-sky1:#27c9d6;--ac-sky2:#7a56f0;--ac-sky3:#1f5fd0;--ac-band:#10121b;--ac-art-sh:drop-shadow(0 10px 16px rgba(0,0,0,.5));
position:relative;width:100%;max-width:440px;max-height:calc(100dvh - 32px);overflow:auto;border-radius:22px;background:var(--ac-bg);color:var(--ac-ink);border:1px solid var(--ac-line);box-shadow:0 40px 100px rgba(0,0,0,.55);text-align:center;user-select:text;font-family:ui-sans-serif,system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;animation:aurora-card-rise .28s cubic-bezier(.23,1,.32,1) both}
[data-theme$='-light'] .aurora-card{--ac-bg:#fbf8f1;--ac-ink:#1a2233;--ac-mute:#4f586b;--ac-line:#e7dfcf;--ac-btn:#1f2a44;--ac-btn-ink:#fff;--ac-focus:#0b7d97;--ac-sky1:#86e3df;--ac-sky2:#c9b8ff;--ac-sky3:#f4d894;--ac-band:#f1f6f3;--ac-art-sh:drop-shadow(0 8px 14px rgba(26,34,51,.22));box-shadow:0 50px 110px rgba(26,34,51,.25),0 8px 24px rgba(26,34,51,.1)}
.aurora-card-band{position:relative;display:flex;align-items:flex-end;justify-content:center;gap:2px;padding:26px 12px 14px;overflow:hidden;background:radial-gradient(260px 150px at 18% 20%,color-mix(in srgb,var(--ac-sky1) 55%,transparent),transparent 70%),radial-gradient(260px 150px at 84% 30%,color-mix(in srgb,var(--ac-sky2) 55%,transparent),transparent 70%),radial-gradient(240px 120px at 50% 110%,color-mix(in srgb,var(--ac-sky3) 50%,transparent),transparent 70%),var(--ac-band)}
.aurora-card-band img{display:block;height:auto;filter:var(--ac-art-sh)}
.aurora-card-band img[data-size=sm]{width:54px;margin-bottom:2px}
.aurora-card-band img[data-size=md]{width:68px;margin-bottom:4px}
.aurora-card-band img[data-size=lg]{width:104px;margin:0 2px}
.aurora-card-body{padding:18px 26px 22px}
.aurora-card-eyebrow{margin:0;font-size:11px;font-weight:600;letter-spacing:.08em;text-transform:uppercase;color:var(--ac-mute)}
.aurora-card-title{margin:8px 0 0;font-family:"Iowan Old Style","Palatino Linotype",Palatino,"Book Antiqua",Georgia,serif;font-size:28px;font-weight:700;line-height:1.08;letter-spacing:-.02em;color:var(--ac-ink)}
.aurora-card-text{margin:12px 0 0;font-size:14px;line-height:1.55;color:var(--ac-mute)}
.aurora-card-text strong{font-weight:600;color:var(--ac-ink)}
.aurora-card-actions{display:flex;flex-direction:column;gap:8px;margin-top:18px}
.aurora-card a.aurora-card-go{display:block;border-radius:999px;padding:12px 18px;font-size:15px;font-weight:600;text-decoration:none;background:var(--ac-btn);color:var(--ac-btn-ink);transition:transform .15s ease,opacity .15s ease}
.aurora-card a.aurora-card-go:hover{transform:translateY(-1px);opacity:.94}
.aurora-card-stay{border:1px solid var(--ac-line);border-radius:999px;padding:11px 18px;font:inherit;font-size:14px;font-weight:500;background:transparent;color:var(--ac-ink);cursor:pointer;transition:background .15s ease}
.aurora-card-stay:hover{background:color-mix(in srgb,var(--ac-ink) 7%,transparent)}
.aurora-card-fine{margin:12px 0 0;font-size:12px;color:var(--ac-mute)}
.aurora-card-x{position:absolute;top:10px;right:10px;z-index:1;display:flex;align-items:center;justify-content:center;width:32px;height:32px;border:0;border-radius:999px;background:color-mix(in srgb,var(--ac-bg) 70%,transparent);color:var(--ac-ink);cursor:pointer}
.aurora-card-x:hover{background:var(--ac-bg)}
.aurora-card a:focus-visible,.aurora-card button:focus-visible{outline:2px solid var(--ac-focus);outline-offset:2px}
@keyframes aurora-card-fade{from{opacity:0}to{opacity:1}}
@keyframes aurora-card-rise{from{opacity:0;transform:translateY(14px) scale(.98)}to{opacity:1;transform:none}}
@media (max-width:420px){.aurora-card-title{font-size:24px}.aurora-card-body{padding:16px 18px 18px}.aurora-card-band img[data-size=sm]{width:44px}.aurora-card-band img[data-size=md]{width:56px}.aurora-card-band img[data-size=lg]{width:88px}}
@media (prefers-reduced-motion:reduce){.aurora-card-scrim,.aurora-card{animation:none}.aurora-card a.aurora-card-go{transition:none}.aurora-card a.aurora-card-go:hover{transform:none}}
`

export function AuroraCard() {
  const [visible, setVisible] = useState(false)
  const cardRef = useRef<HTMLDivElement>(null)
  const goRef = useRef<HTMLAnchorElement>(null)
  const returnFocusRef = useRef<Element | null>(null)

  useEffect(() => {
    setVisible(!isAuroraCardDismissed())
  }, [])

  const close = useCallback(() => {
    rememberAuroraCardDismissed()
    setVisible(false)
    const previous = returnFocusRef.current
    if (previous instanceof HTMLElement && previous.isConnected) {
      previous.focus()
    }
  }, [])

  useEffect(() => {
    if (!visible) return
    returnFocusRef.current = document.activeElement
    goRef.current?.focus()

    function onKeyDown(event: KeyboardEvent) {
      if (event.key === 'Escape') {
        event.stopPropagation()
        close()
        return
      }
      if (event.key !== 'Tab') return
      // Keep Tab inside the card while it is open.
      const items = cardRef.current?.querySelectorAll<HTMLElement>('a, button')
      if (!items || items.length === 0) return
      const first = items[0]
      const last = items[items.length - 1]
      const active = document.activeElement
      if (!cardRef.current?.contains(active)) {
        event.preventDefault()
        first.focus()
      } else if (event.shiftKey && active === first) {
        event.preventDefault()
        last.focus()
      } else if (!event.shiftKey && active === last) {
        event.preventDefault()
        first.focus()
      }
    }
    document.addEventListener('keydown', onKeyDown, true)
    return () => document.removeEventListener('keydown', onKeyDown, true)
  }, [visible, close])

  if (!visible) return null

  return (
    <div
      className="aurora-card-scrim"
      data-testid="aurora-card-scrim"
      onMouseDown={(event) => {
        // Outside click: only when the press starts on the scrim itself.
        if (event.target === event.currentTarget) close()
      }}
      onContextMenu={(event) => event.stopPropagation()}
    >
      <style>{CARD_CSS}</style>
      <div
        ref={cardRef}
        className="aurora-card"
        role="dialog"
        aria-modal="true"
        aria-labelledby="aurora-card-title"
        aria-describedby="aurora-card-text"
      >
        <button
          type="button"
          className="aurora-card-x"
          onClick={close}
          aria-label="Close"
        >
          <svg
            viewBox="0 0 16 16"
            width="14"
            height="14"
            fill="none"
            stroke="currentColor"
            strokeWidth="1.75"
            strokeLinecap="round"
            aria-hidden="true"
          >
            <path d="M3.5 3.5l9 9M12.5 3.5l-9 9" />
          </svg>
        </button>
        <div className="aurora-card-band" aria-hidden="true">
          {AGENTS.map((agent) => (
            <img
              key={agent.file}
              src={`/aurora/${agent.file}.webp`}
              alt=""
              data-size={agent.size}
              width={agent.file === 'aurora' ? 192 : 144}
              height={agent.file === 'aurora' ? 192 : 144}
              draggable={false}
            />
          ))}
        </div>
        <div className="aurora-card-body">
          <p className="aurora-card-eyebrow">
            From the maker of Hermes Workspace
          </p>
          <h2 id="aurora-card-title" className="aurora-card-title">
            {AURORA_CARD_HEADLINE}
          </h2>
          <p id="aurora-card-text" className="aurora-card-text">
            Aurora is what we built next: your AI team, running on your own
            computer. Bring your own agents and harness, and run them as one
            team. <strong>Hermes Workspace stays free and open source.</strong>
          </p>
          <div className="aurora-card-actions">
            <a
              ref={goRef}
              className="aurora-card-go"
              href={AURORA_URL}
              target="_blank"
              rel="noopener noreferrer"
              onClick={close}
            >
              Join the waitlist
            </a>
            <button type="button" className="aurora-card-stay" onClick={close}>
              Stay on Hermes Workspace
            </button>
          </div>
          <p className="aurora-card-fine">
            Private beta on Mac, Windows and iPhone.
          </p>
        </div>
      </div>
    </div>
  )
}

const UI_SLASH_COMMANDS = new Set([
  'new',
  'clear',
  'model',
  'save',
  'skills',
  'skin',
  'help',
])

// Mirrors Hermes' agent.skill_commands.slugify_skill_name so /skill-name resolves.
function slugifySkillName(name: string): string {
  return name
    .toLowerCase()
    .replaceAll(' ', '-')
    .replaceAll('_', '-')
    .replace(/[^\p{L}\p{N}_-]/gu, '')
    .replace(/-{2,}/g, '-')
    .replace(/^-+|-+$/g, '')
}

export function buildSkillInvocationCommand(name: string): string {
  const trimmed = name.trim()
  const slug = slugifySkillName(trimmed)
  // shortcut: only the UI's own slash commands are checked for collisions; Hermes
  // reserves more core commands and falls back to `/skill <name>` via this branch too
  // only for names we know, so a rare core-colliding skill relies on the backend notice.
  if (slug && !trimmed.includes('/') && !UI_SLASH_COMMANDS.has(slug)) {
    return `/${slug} `
  }
  return `/skill ${trimmed} `
}

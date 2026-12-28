//  @ts-check

import { tanstackConfig } from '@tanstack/eslint-config'

export default [
  ...tanstackConfig,
  {
    ignores: [
      'eslint.config.js',
      'prettier.config.js',
      'vite.config.ts',
      'apps/extension/**',
      'server-entry.js',
      'scripts/generate-pwa-icons.js',
      'public/**',
    ],
  },
]

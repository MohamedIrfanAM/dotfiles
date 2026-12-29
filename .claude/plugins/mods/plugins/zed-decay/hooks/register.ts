import type { Register, ThemeColors, ThemeSetArgs } from 'claude-code'

import { makeColors } from './make-colors.js'

// Colors from ~/.config/zed/themes/decay.json, the theme Zed uses:
// "Decay" for dark mode and "Light Decay" for light mode (theme.mode = system).
const { theme, problems } = makeColors({
  label: 'Zed Decay',
  roles: {
    // Zed's accent/info blue, error red, success green, warning yellow, and the magenta it uses for keywords
    accent: '#70a5eb',
    danger: '#e05f65',
    success: '#78dba9',
    warning: '#f1cf8a',
    pro: '#c68aee',
  },
  dark: {
    gray: {
      anchors: {
        'surface-0': '#15191d', // background / panel.background
        'surface-1': '#171b20', // editor.background
        // Zed's elevated_surface (#21262e) and text (#b6beca) together fail Desktop's
        // contrast check, so menus sit a shade darker and text a shade brighter.
        'surface-2': '#1a1e24',
        'surface-3': '#1e232a',
        'text-primary': '#c0c7d2',
        'text-secondary': '#9aa1ab',
        'text-muted': '#7e858e', // text.muted
      },
    },
    git: {
      added: '#78dba9',
      removed: '#e05f65',
      modified: '#f1cf8a',
      conflicting: '#e89777',
    },
  },
  light: {
    roles: {
      accent: '#234d87',
      danger: '#903035',
      success: '#3c6843',
      warning: '#a08652',
      pro: '#7f529d',
    },
    gray: {
      anchors: {
        'surface-0': '#d9dce1', // background
        'surface-1': '#dee1e6', // editor.background
        'surface-2': '#e4e7eb',
        'surface-3': '#e4e7eb',
        'text-primary': '#101419', // text
        'text-secondary': '#3a3e44',
        'text-muted': '#585c61', // text.muted
      },
    },
    git: {
      added: '#3c6843',
      removed: '#903035',
      modified: '#a08652',
      conflicting: '#a06d52',
    },
  },
})

// Zed's agent panel puts your message in a bordered card on the editor background.
const colors: ThemeColors = {
  ...theme,
  inputs: {
    ...theme.inputs,
    dark: { ...theme.inputs?.dark, 'bg-user-message': '#21262e', 'text-user-message': '#c0c7d2' },
    light: { ...theme.inputs?.light, 'bg-user-message': '#cfd2d7', 'text-user-message': '#101419' },
  },
}

const PLAIN: ThemeSetArgs = { colors }

// Zed's ui_font_family and agent_ui_font_family are .ZedMono (14pt there, 13 here to read smaller in Desktop); the buffer is JetBrains Mono.
const LOOK: ThemeSetArgs = {
  colors,
  style: {
    Text: { fontFamily: ['mono'], fontSize: 13, lineHeight: 20 },
    Heading: { fontFamily: ['mono'], fontWeight: 'semibold' },
    UserMessage: {
      backgroundColor: 'bg-user-message',
      color: 'text-user-message',
      radius: 6,
      borderWidth: 1,
      borderColor: 'surface-3',
      paddingX: 12,
      paddingY: 8,
      shadow: 'none',
    },
    ToolUse: { fontFamily: ['code'] },
  },
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    const unpainted = problems.find(line => line.startsWith("Desktop won't paint"))

    if (unpainted !== undefined) {
      $.ui.toast(`zed-decay: ${unpainted}`)
    }

    try {
      const set = await $.theme.set(LOOK)

      if (!set.isDrawn) {
        $.ui.log(`zed-decay: theme not drawn here (${set.reason})`)
      }
    } catch (error) {
      // An older build that refuses `style`: keep the colors at least.
      $.ui.log(`zed-decay: ${String(error)}`)
      await $.theme.set(PLAIN)
    }

    return next(e)
  })
}

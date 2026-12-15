const THEMES = { light: '#ffffff', dark: '#111111' };

// The background for a banner. A colour option wins over the theme.
export function bannerBackground(options = {}) {
    return options.colour ?? THEMES[options.theme ?? 'light'];
}

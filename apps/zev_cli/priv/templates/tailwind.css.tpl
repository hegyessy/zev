/* Theme and utilities preserve your existing CSS. To opt into Tailwind's
   browser reset, replace these imports with: @import "tailwindcss" source(none); */
@layer theme, base, components, utilities;
@import "tailwindcss/theme.css" layer(theme);
@import "tailwindcss/utilities.css" layer(utilities) source(none);
@import "../priv/static/site.css" layer(components);
@source "../priv/views";
@source "../src";

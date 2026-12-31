/* This stylesheet belongs only to the published field-notes bundle. */
.field-notes { margin: 0; background: #f1eee5; color: #183c35; font-family: Georgia, serif; }
.field-notes-nav { display: flex; justify-content: space-between; gap: 1rem; padding: 1.5rem 5vw; border-bottom: 1px solid #a3b1a1; font: .8rem system-ui, sans-serif; text-transform: uppercase; letter-spacing: .08em; }
.field-notes a { color: inherit; }
.field-notes-story { display: grid; grid-template-columns: minmax(12rem, 1fr) minmax(0, 1.3fr); gap: 6vw; max-width: 80rem; margin: auto; padding: 5vw; }
.field-notes-story article { max-width: 42rem; font-size: 1.15rem; line-height: 1.7; }
.field-notes h1 { font-size: clamp(2.4rem, 5vw, 4.8rem); line-height: 1.05; font-weight: normal; letter-spacing: -.04em; }
.field-notes h2 { font-weight: normal; }
.field-notes-date { font: .75rem system-ui, sans-serif; letter-spacing: .08em; text-transform: uppercase; }
.field-notes blockquote { margin: 2rem 0; padding: 0 1.4rem; border-left: 3px solid #b75a36; font-style: italic; }
.field-notes-art { display: flex; align-items: end; min-height: 32rem; padding: 2rem; box-sizing: border-box; background: radial-gradient(ellipse at 25% 20%, #e7b766 0 18%, transparent 18.5%), radial-gradient(ellipse at 70% 70%, #53745b 0 35%, transparent 35.5%), #b75a36; border-radius: 45% 45% 0 0; }
.field-notes-art span { color: #f9f1d9; font-size: clamp(3rem, 6vw, 6rem); line-height: .95; }
.field-notes img { max-width: 100%; height: auto; }
@media (max-width: 650px) { .field-notes-story { grid-template-columns: 1fr; padding: 1.5rem; } .field-notes-art { min-height: 17rem; } .field-notes-nav span { max-width: 12rem; text-align: right; } }

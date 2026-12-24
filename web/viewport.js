// A same-origin frame keeps the browser's pinch scale out of Flutter's
// device-pixel ratio, so the canvas and hit targets stay aligned.
const app = document.createElement('iframe');
app.title = 'Clash-X';
app.src = 'console.html' + location.search + location.hash;
app.addEventListener('load', () => {
  const page = app.contentDocument;
  if (!page) {
    // Some reverse proxies disallow all framing. Open the console directly.
    location.replace(app.src);
    return;
  }
  const viewport = window.visualViewport;
  if (viewport) {
    // At fit, leave vertical drags to Flutter lists. Allow for rounding.
    const updatePan = () => {
      const zoomed = viewport.width < document.documentElement.clientWidth - 1;
      page.body.classList.toggle('zoomed', zoomed);
    };
    viewport.addEventListener('resize', updatePan);
    updatePan();
  }
  app.focus();
}, { once: true });
document.body.appendChild(app);

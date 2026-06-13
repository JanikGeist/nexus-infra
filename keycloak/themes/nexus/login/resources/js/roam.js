// Drives the roaming green background glow (see nexus.css → .login-pf body::before).
//
// The overlay reads its mask position from two CSS custom properties,
// --nexus-roam-x / --nexus-roam-y. Rather than easing between fixed waypoints
// (which stops dead at each one), we use a continuous "wander": the glow moves
// at a steady speed while its heading drifts via a random walk, so it never
// pauses and the turns stay smooth. A gentle inward steer near the edges keeps
// it on-screen without hard bounces. The path is genuinely random and never
// repeats; the deterministic CSS @keyframes remain the no-JS fallback.
//
// Adding `nexus-js` to <html> switches the CSS off its keyframe animation and
// hands position control to these variables.
(function () {
  var root = document.documentElement;
  root.classList.add('nexus-js');

  // Honour reduced-motion: leave the glow parked at the CSS default position.
  if (window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
    return;
  }

  // Position in viewport percent; heading in radians.
  var x = Math.random() * 100;
  var y = Math.random() * 100;
  var angle = Math.random() * Math.PI * 2;

  var SPEED = 7;        // percent of viewport per second — overall drift pace
  var TURN = 1.1;       // max heading change (rad/s) from the random walk
  var MARGIN = 24;      // percent from each edge where the inward steer kicks in
  var EDGE_GAIN = 1.6;  // how firmly it turns away from the edges

  var last = 0;

  function frame(now) {
    if (!last) last = now;
    var dt = Math.min(0.05, (now - last) / 1000); // clamp dt across tab stalls
    last = now;

    // Random walk on the heading — smooth, continuous direction changes.
    angle += (Math.random() - 0.5) * 2 * TURN * dt;

    // Soft edge avoidance: build an inward push vector that grows as the glow
    // nears a border, then bend the heading toward it (no abrupt bounce).
    var ex = 0, ey = 0;
    if (x < MARGIN) ex = (MARGIN - x) / MARGIN;
    else if (x > 100 - MARGIN) ex = -(x - (100 - MARGIN)) / MARGIN;
    if (y < MARGIN) ey = (MARGIN - y) / MARGIN;
    else if (y > 100 - MARGIN) ey = -(y - (100 - MARGIN)) / MARGIN;

    var vx = Math.cos(angle) + ex * EDGE_GAIN;
    var vy = Math.sin(angle) + ey * EDGE_GAIN;
    angle = Math.atan2(vy, vx);

    // Integrate position at constant speed.
    x += Math.cos(angle) * SPEED * dt;
    y += Math.sin(angle) * SPEED * dt;

    // Safety clamp in case dt spikes push it past the soft margin.
    x = Math.max(-6, Math.min(106, x));
    y = Math.max(-6, Math.min(106, y));

    root.style.setProperty('--nexus-roam-x', x.toFixed(2) + '%');
    root.style.setProperty('--nexus-roam-y', y.toFixed(2) + '%');

    requestAnimationFrame(frame);
  }

  requestAnimationFrame(frame);
})();

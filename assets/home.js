// The three small demos on the home page. Without JavaScript the pictures and text still stand on their own.
(() => {
  const films = ["Charge", "Northside Sports", "Singularity", "Sprite Fright"];
  const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
  const $ = (s) => document.querySelector(s);
  const speaker = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 9v6h4l5 4V5L8 9zM16.500 9a4 4 0 0 1 0 6M19 6.500a8 8 0 0 1 0 11"/></svg>';
  let tv = 0, phone = 1;

  const room = (i) => { tv = i; if (phone === tv) phone = (tv + 1) % 4; draw(); };
  const tiles = films.map((name, i) => {
    const b = document.createElement("button");
    b.type = "button"; b.className = "tile"; b.innerHTML = speaker;
    b.setAttribute("aria-label", "Hear " + name);
    b.onclick = () => room(i);
    $(".tiles").append(b);
    return b;
  });
  const picks = films.map((name, i) => {
    const b = document.createElement("button");
    b.type = "button"; b.onclick = () => { phone = i; draw(); };
    $(".handset-list").append(b);
    return b;
  });
  const marks = films.map((name, i) => {
    const b = document.createElement("button");
    b.type = "button"; b.setAttribute("aria-label", "Play " + name + " in the room"); b.onclick = () => room(i);
    $(".marks").append(b);
    return b;
  });

  function draw() {
    films.forEach((name, i) => {
      tiles[i].setAttribute("aria-pressed", i === tv);
      picks[i].textContent = i === tv ? name + " (on TV)" : name;
      picks[i].disabled = i === tv;
      picks[i].setAttribute("aria-pressed", i === phone);
      marks[i].className = i === tv ? "tv" : i === phone ? "ph" : "";
      marks[i].innerHTML = i === tv ? "<em>Room</em>" : i === phone ? "<em>iPhone</em>" : "";
      marks[i].setAttribute("aria-pressed", i === tv);
    });
    $("#mv-heard").textContent = "On your TV you’d hear " + films[tv] + ".";
    $("#room-now").textContent = films[tv];
    $("#you-now").textContent = films[phone];
  }
  draw();

  // Plays while on screen, unless the visitor paused it or asked for less motion.
  function player(video, buttons, area = video) {
    let wanted = !still, seen = false;
    const label = () => buttons.forEach((b) => { b.textContent = wanted ? "Pause" : "Play"; });
    const apply = () => { if (wanted && seen) video.play().catch(() => { wanted = false; label(); }); else video.pause(); label(); };
    buttons.forEach((b) => { b.onclick = () => { wanted = !wanted; apply(); }; });
    // Wait for the page, so the videos don't slow down its first picture on a phone.
    addEventListener("load", () => new IntersectionObserver(([e]) => { seen = e.isIntersecting; apply(); }, { threshold: 0.2 }).observe(area));
    label();
  }

  player($("#mv"), [$("#mv-play")]);
  const lv = $("#lv"), listen = $("#listen");
  lv.src = $("#mv").src;
  lv.addEventListener("playing", () => listen.classList.add("on"));
  lv.addEventListener("pause", () => listen.classList.remove("on"));
  player(lv, [$("#lv-play")]);

  // One film drawn on both screens, so they can't drift apart.
  const film = $("#join-v");
  const screens = [...document.querySelectorAll(".room canvas")].map((c) => c.getContext("2d"));
  const paint = (img) => screens.forEach((s) => s.drawImage(img, 0, 0, 960, 540));
  const poster = new Image(); poster.onload = () => { if (film.paused) paint(poster); }; poster.src = "assets/join.jpg";
  const tick = () => { if (film.paused) return; paint(film); requestAnimationFrame(tick); };
  film.addEventListener("playing", tick);
  player(film, [...document.querySelectorAll(".room .play")], $(".rooms"));
})();

/// The phone page: clock, weather, the monitor switch and the app keys. It updates
/// itself in place; nothing reloads.
enum DeckPage {
    static func html(owner: Side?) -> String {
        let switches = Side.allCases.map { side -> String in
            """
            <button class="switch to-\(side.rawValue)" data-post="/switch/\(side.rawValue)" aria-label="Switch to \(side.title)"><span class="from">\(Art.side(side.other))</span><span class="to">\(Art.arrow)</span>\(Art.side(side))</button>
            """
        }.joined()
        return """
        <!doctype html><html lang="en"><head>
        <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <meta name="apple-mobile-web-app-capable" content="yes"><meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
        <meta name="theme-color" content="#000000"><title>Desk deck</title>
        <style>\(style)</style></head>
        <body data-owner="\(owner?.rawValue ?? "")"><main class="deck">
        <div class="panel">
        <header>
        <div><p class="time"><span id="clock"></span><span id="ampm"></span></p><p id="date"></p></div>
        <div class="weather" id="weather" hidden><p class="now"><span id="sky"></span><span id="temp"></span></p><p id="range"></p></div>
        </header>
        <div class="switches">\(switches)</div>
        </div>
        <div class="keys">\(keys(.personal))<div class="rule"></div>\(keys(.work))</div>
        <p id="status" role="status"></p>
        </main><script src="/app.js"></script></body></html>
        """
    }

    private static func keys(_ side: Side) -> String {
        let all = DeskApps.all.filter { $0.side == side }.map { key($0) }.joined()
        return """
        <section class="side \(side.rawValue)" aria-label="\(side.title)"><h2>\(Art.side(side))</h2><div class="grid">\(all)</div></section>
        """
    }

    private static func key(_ app: DeskApp) -> String {
        var side = ""
        if let alarm = app.alarm {
            let minutes = alarm.minutes.map { String($0) }.joined(separator: ",")
            side = "<button class=\"toggle\" data-minutes=\"\(minutes)\" data-from=\"\(alarm.from)\" data-until=\"\(alarm.until)\" aria-label=\"\(app.title) alarm\" aria-pressed=\"true\"><span class=\"on-icon\">\(Art.bell)</span><span class=\"off-icon\">\(Art.bellOff)</span><span class=\"when\"></span></button>"
        }
        if app.cycles {
            side = "<button class=\"next\" data-post=\"/next/\(app.id)\" aria-label=\"Next \(app.title) window\">\(Art.nextWindow)</button>"
        }
        return "<div class=\"key\"><button class=\"app\" data-post=\"/open/\(app.id)\" aria-label=\"\(app.title)\"><img src=\"/icon/\(app.id)\" alt=\"\(app.title)\"></button>\(side)</div>"
    }

    static let style = """
    *{box-sizing:border-box;margin:0;padding:0}
    html{background:#000}
    body{min-height:100vh;background:#000;color:#f2f3f5;font-family:-apple-system,system-ui,sans-serif;cursor:pointer;-webkit-tap-highlight-color:transparent;-webkit-user-select:none;user-select:none;padding:14px 16px;padding:calc(14px + env(safe-area-inset-top)) calc(16px + env(safe-area-inset-right)) calc(14px + env(safe-area-inset-bottom)) calc(16px + env(safe-area-inset-left))}
    [hidden]{display:none!important}
    .deck{max-width:380px;margin:0 auto}
    header{display:flex;justify-content:space-between;align-items:flex-end;white-space:nowrap}
    .time{line-height:1;white-space:nowrap}
    #clock{font-size:28px;font-weight:300;font-variant-numeric:tabular-nums}
    #ampm{margin-left:3px;font-size:11px;color:#8b909c}
    #date{margin-top:3px;font-size:12px;color:#b9bdc7}
    .weather{margin-left:auto;padding-left:10px;text-align:right}
    .now{font-size:20px;font-weight:300;line-height:28px}
    #sky{margin-right:5px;font-size:17px}
    #range{margin-top:3px;font-size:12px;color:#8b909c}
    button{display:flex;align-items:center;justify-content:center;border:1px solid #2a2c33;background:#17181c;color:#fff;font:inherit;cursor:pointer;-webkit-appearance:none;appearance:none;touch-action:manipulation}
    button:active{transform:scale(.93);background:#262932}
    button:focus-visible{outline:2px solid #fff;outline-offset:2px}
    svg{display:block;flex:none}
    .switch{width:100%;height:52px;margin-top:12px;border-radius:14px}
    .switch svg{width:30px;height:30px}
    .from{opacity:.45}
    .to{display:flex;margin:0 22px;opacity:.7}
    .to-work{border-color:#2d8f82;background:#0c302c}
    .to-personal{border-color:#6f60c4;background:#231d4a}
    body[data-owner="work"] .to-work,body[data-owner="personal"] .to-personal{display:none}
    body[data-owner=""] .from,body[data-owner=""] .to{display:none}
    .keys{display:grid;grid-template-columns:minmax(0,1fr) 1px minmax(0,1.15fr);grid-column-gap:10px;margin-top:18px;padding-top:14px;border-top:1px solid #22242a}
    .rule{background:#22242a}
    h2{display:flex;justify-content:center;margin-bottom:12px}
    h2 svg{width:22px;height:22px}
    .personal h2{color:#9d8cff}
    .work h2{color:#3cc8b4}
    .grid{display:grid;grid-template-columns:minmax(0,1fr);grid-gap:10px;align-content:start}
    .key{display:flex}
    .app{flex:1;min-width:0;height:56px;border-radius:14px}
    .app img{width:40px;height:40px;object-fit:contain}
    .next,.toggle{flex:none;width:48px;height:56px;margin-left:6px;border-radius:12px}
    .next{border-color:#22242a;background:#101114;color:#3cc8b4}
    .next svg{width:20px;height:20px}
    .toggle{flex-direction:column;border-color:#6b4c12;background:#241a06;color:#ffb020;font-size:11px;font-variant-numeric:tabular-nums}
    .toggle svg{width:17px;height:17px;margin-bottom:3px}
    .toggle .off-icon,.toggle.off .on-icon{display:none}
    .toggle.off{border-color:#2a2c33;background:#101114;color:#8b909c}
    .toggle.off .off-icon{display:block}
    .busy{animation:busy .6s ease-in-out infinite alternate}
    @keyframes busy{to{opacity:.4}}
    #status{min-height:18px;margin-top:14px;text-align:center;font-size:13px;color:#b9bdc7}
    .offline .keys,.offline .switches{opacity:.35}
    @media (orientation:portrait) and (max-height:600px){.switch{height:46px;margin-top:10px}.keys{margin-top:12px;padding-top:10px}h2{margin-bottom:8px}.grid{grid-gap:8px}.app,.next,.toggle{height:48px}.app img{width:34px;height:34px}#status{margin-top:8px}}
    @media (orientation:landscape) and (max-height:500px){
    .deck{display:grid;grid-template-columns:minmax(0,1fr) 340px;grid-column-gap:20px;max-width:720px;align-items:center}
    .keys{margin-top:0;padding-top:0;border-top:0}
    h2{margin-bottom:6px}
    .grid{grid-gap:6px}
    .app,.next,.toggle{height:44px}
    .app img{width:32px;height:32px}
    .toggle svg{margin-bottom:1px}
    #status{grid-column:1/-1;margin-top:4px}
    }
    @media (orientation:landscape) and (max-width:600px){.deck{grid-template-columns:minmax(0,1fr) 300px;grid-column-gap:14px}header{flex-direction:column;align-items:flex-start}.weather{margin:8px 0 0;padding:0;text-align:left}.switch{height:48px;margin-top:10px}}
    @media (orientation:landscape) and (max-height:300px){h2{margin-bottom:4px}h2 svg{width:18px;height:18px}.grid{grid-gap:5px}.app,.next,.toggle{height:38px}.app img{width:28px;height:28px}.next svg{width:18px;height:18px}.toggle{font-size:10px}.toggle svg{width:14px;height:14px;margin-bottom:0}}
    @media (max-width:359px){.keys{grid-column-gap:8px}.next,.toggle{width:42px;margin-left:5px}}
    @media (prefers-reduced-motion:reduce){.busy{animation:none}}
    """

    // Kept to older JavaScript so it runs on an old phone.
    static let script = #"""
    (function () {
      "use strict";
      var body = document.body;
      var days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
      var months = ["January", "February", "March", "April", "May", "June", "July",
        "August", "September", "October", "November", "December"];
      function byId(id) { return document.getElementById(id); }
      function pad(n) { return (n < 10 ? "0" : "") + n; }
      function clockText(date) { return (date.getHours() % 12 || 12) + ":" + pad(date.getMinutes()); }

      function request(method, path, done) {
        var xhr = new XMLHttpRequest();
        xhr.open(method, path);
        xhr.timeout = 15000;
        xhr.onload = function () {
          var data = null;
          try { data = JSON.parse(xhr.responseText); } catch (error) { data = null; }
          done(xhr.status === 200 ? data : null, xhr.status);
        };
        xhr.onerror = xhr.ontimeout = function () { done(null, 0); };
        xhr.send();
      }

      // Status line
      var statusTimer = null;
      var soundReady = false;
      function rest() {
        byId("status").textContent = soundReady || !toggle || !alarmOn
          ? "" : "Tap anywhere to turn on the alarm sound";
      }
      function say(text, stay) {
        clearTimeout(statusTimer);
        byId("status").textContent = text;
        if (!stay) { statusTimer = setTimeout(rest, 4000); }
      }

      // Alarm: a ting on a schedule, with a key that turns it off.
      var toggle = document.querySelector(".toggle");
      var minutes = toggle ? toggle.getAttribute("data-minutes").split(",").map(Number) : [];
      var fromHour = toggle ? Number(toggle.getAttribute("data-from")) : 0;
      var untilHour = toggle ? Number(toggle.getAttribute("data-until")) : 0;
      var alarmOn = true;
      try { alarmOn = window.localStorage.getItem("alarm") !== "off"; } catch (error) { alarmOn = true; }
      var rangFor = "";
      var audio = null;
      var awake = null;

      function setSound(ready) {
        if (ready === soundReady) { return; }
        soundReady = ready;
        rest();
      }
      // A phone only allows sound after a tap, so the first tap sets it up.
      function unlockSound() {
        var Context = window.AudioContext || window.webkitAudioContext;
        keepAwake();
        if (!Context) { return; }
        if (!audio) { audio = new Context(); }
        if (audio.state !== "running" && audio.resume) { audio.resume(); }
        var source = audio.createBufferSource();
        source.buffer = audio.createBuffer(1, 1, 22050);
        source.connect(audio.destination);
        source.start(0);
        setTimeout(function () { setSound(audio.state === "running"); }, 150);
      }
      // One ting. If the phone has paused sound, it is skipped, not saved up for later.
      function ting() {
        if (!audio) { return; }
        if (audio.state === "running") { strike(); return; }
        if (!audio.resume) { return; }
        var asked = Date.now();
        audio.resume().then(function () { if (Date.now() - asked < 3000) { strike(); } });
      }
      // A small bell: three sine tones that fade out together.
      function strike() {
        var at = audio.currentTime + 0.02;
        [[1760, 0.6], [2637, 0.25], [4186, 0.1]].forEach(function (partial) {
          var tone = audio.createOscillator();
          var volume = audio.createGain();
          tone.type = "sine";
          tone.frequency.value = partial[0];
          volume.gain.setValueAtTime(0.001, at);
          volume.gain.exponentialRampToValueAtTime(partial[1], at + 0.008);
          volume.gain.exponentialRampToValueAtTime(0.001, at + 1.3);
          tone.connect(volume);
          volume.connect(audio.destination);
          tone.start(at);
          tone.stop(at + 1.35);
        });
      }
      function keepAwake() {
        if (!navigator.wakeLock || awake || document.hidden) { return; }
        awake = "asking";
        navigator.wakeLock.request("screen").then(function (lock) {
          awake = lock;
          lock.addEventListener("release", function () { awake = null; });
        }, function () { awake = null; });
      }
      function slot(date, minute) { return date.toDateString() + " " + date.getHours() + ":" + minute; }
      function nextRing(now) {
        for (var day = 0; day < 2; day += 1) {
          for (var hour = fromHour; hour < untilHour; hour += 1) {
            for (var i = 0; i < minutes.length; i += 1) {
              var at = new Date(now.getFullYear(), now.getMonth(), now.getDate() + day, hour, minutes[i]);
              if (at > now) { return at; }
            }
          }
        }
        return null;
      }
      // The minute that is due now, allowing a late check of up to two minutes.
      function dueMinute(now) {
        if (now.getHours() < fromHour || now.getHours() >= untilHour) { return null; }
        for (var i = 0; i < minutes.length; i += 1) {
          var late = now.getMinutes() - minutes[i];
          if (late >= 0 && late < 2) { return minutes[i]; }
        }
        return null;
      }
      function showAlarm(now) {
        if (!toggle) { return; }
        var next = nextRing(now);
        toggle.classList.toggle("off", !alarmOn);
        toggle.setAttribute("aria-pressed", alarmOn ? "true" : "false");
        toggle.querySelector(".when").textContent = alarmOn && next ? clockText(next) : "Off";
      }
      function checkAlarm(now) {
        showAlarm(now);
        if (!toggle || !alarmOn) { return; }
        var due = dueMinute(now);
        if (due !== null && rangFor !== slot(now, due)) {
          rangFor = slot(now, due);
          ting();
        }
      }
      function setAlarm(on) {
        var now = new Date();
        alarmOn = on;
        try { window.localStorage.setItem("alarm", on ? "on" : "off"); } catch (error) { /* kept until reload */ }
        if (on) {
          // Turning it on plays the sound once and does not replay a ring already due.
          var due = dueMinute(now);
          if (due !== null) { rangFor = slot(now, due); }
          ting();
        }
        showAlarm(now);
        say(on ? "Alarm on" : "Alarm off. No sound until you turn it on.");
      }

      function tick() {
        var now = new Date();
        byId("clock").textContent = clockText(now);
        byId("ampm").textContent = now.getHours() < 12 ? "AM" : "PM";
        byId("date").textContent = days[now.getDay()] + ", " + months[now.getMonth()] + " " + now.getDate();
        if (audio) { setSound(audio.state === "running"); }
        checkAlarm(now);
      }

      // Weather
      function sky(code, isDay) {
        if (code === 0) { return isDay ? "☀️" : "🌙"; }
        if (code <= 2) { return isDay ? "⛅️" : "☁️"; }
        if (code === 3) { return "☁️"; }
        if (code <= 48) { return "🌫️"; }
        if (code <= 67 || (code >= 80 && code <= 82)) { return "🌧️"; }
        if (code <= 86) { return "🌨️"; }
        return "⛈️";
      }
      function loadWeather() {
        request("GET", "/weather", function (report) {
          var good = report && typeof report.temperature === "number";
          if (good) {
            byId("sky").textContent = sky(report.code, report.isDay);
            byId("temp").textContent = Math.round(report.temperature) + "°F";
            var range = Math.round(report.high) + "° / " + Math.round(report.low) + "°";
            if (typeof report.rain === "number") { range += ", " + Math.round(report.rain) + "% rain"; }
            byId("range").textContent = range;
            byId("weather").title = report.place;
            byId("weather").hidden = false;
          }
          setTimeout(loadWeather, good ? 600000 : 30000);
        });
      }

      // Monitor owner and connection
      var misses = 0;
      var linked = null;
      function reloadWorkIcons() {
        Array.prototype.forEach.call(document.querySelectorAll(".work img"), function (image) {
          var fresh = image.getAttribute("src").split("?")[0] + "?at=" + Date.now();
          var loader = new Image();
          loader.onload = function () { image.src = fresh; };
          loader.src = fresh;
        });
      }
      function check(done) {
        request("GET", "/state", function (state, code) {
          if (state) {
            if (body.classList.contains("offline")) {
              body.classList.remove("offline");
              rest();
            }
            misses = 0;
            body.setAttribute("data-owner", state.owner || "");
            if (state.linked && linked === false) { reloadWorkIcons(); }
            linked = state.linked;
          } else if (code === 401) {
            body.classList.add("offline");
            say("This phone is signed out. Copy the phone control link again.", true);
          } else {
            misses += 1;
            if (misses >= 2) {
              body.classList.add("offline");
              say("Can't reach the Personal Mac", true);
            }
          }
          if (done) { done(); }
        });
      }
      function poll() { check(function () { setTimeout(poll, 3000); }); }

      document.addEventListener("touchend", unlockSound);
      document.addEventListener("click", function (event) {
        unlockSound();
        var button = event.target.closest ? event.target.closest("button") : null;
        if (!button) { return; }
        if (button === toggle) { setAlarm(!alarmOn); return; }
        var path = button.getAttribute("data-post");
        if (!path || button.classList.contains("busy")) { return; }
        button.classList.add("busy");
        request("POST", path, function (reply) {
          button.classList.remove("busy");
          say(reply ? reply.message : "That did not go through. Try again.");
          check();
        });
      });
      document.addEventListener("visibilitychange", function () {
        if (!document.hidden) { keepAwake(); tick(); check(); }
      });

      tick();
      setInterval(tick, 1000);
      rest();
      poll();
      loadWeather();
    }());
    """#
}

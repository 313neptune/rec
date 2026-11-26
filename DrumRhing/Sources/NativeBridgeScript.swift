/// JavaScript injected before Drum Rhing's own scripts run.
///
/// 1. `window.pywebview.api.save_file(name, base64)` — Drum Rhing already looks for this
///    desktop-app hook in `dlBlob()`, so every export (WAV loops, mixes, project files)
///    goes straight to native code instead of a browser download.
/// 2. A minimal `navigator.requestMIDIAccess` backed by CoreMIDI, since WebKit has no Web MIDI.
enum NativeBridgeScript {
    static let source = #"""
    (function () {
      if (window.__rhingNativeShell) return;
      window.__rhingNativeShell = 'ios';
      var handlers = window.webkit && window.webkit.messageHandlers;
      if (!handlers) return;

      // ---- File export bridge ------------------------------------------------
      window.pywebview = window.pywebview || {};
      window.pywebview.api = window.pywebview.api || {};
      window.pywebview.api.save_file = function (name, b64) {
        return handlers.rhingSave.postMessage({ name: String(name || 'drum-rhing-export'), b64: String(b64 || '') });
      };

      // ---- Web MIDI (input only) ---------------------------------------------
      if (navigator.requestMIDIAccess) return;
      var inputs = new Map();
      var outputs = new Map();
      var access = { inputs: inputs, outputs: outputs, sysexEnabled: false, onstatechange: null,
                     addEventListener: function () {}, removeEventListener: function () {} };

      function setInputs(list, silent) {
        var previous = new Map(inputs);
        inputs.clear();
        (list || []).forEach(function (d) {
          var port = previous.get(d.id) || {
            id: d.id, name: d.name, manufacturer: d.manufacturer || '', version: '',
            type: 'input', state: 'connected', connection: 'open', onmidimessage: null,
            open: function () { return Promise.resolve(port); },
            close: function () { return Promise.resolve(port); },
            addEventListener: function () {}, removeEventListener: function () {}
          };
          inputs.set(d.id, port);
        });
        if (!silent && typeof access.onstatechange === 'function') {
          try { access.onstatechange({ port: null, target: access }); } catch (e) { console.error(e); }
        }
      }

      window.__rhingMIDI = {
        setInputs: function (list) { setInputs(list, false); },
        message: function (id, bytes) {
          var port = inputs.get(id);
          if (port && typeof port.onmidimessage === 'function') {
            try {
              port.onmidimessage({ data: new Uint8Array(bytes), timeStamp: performance.now(), target: port, currentTarget: port });
            } catch (e) { console.error(e); }
          }
        }
      };

      navigator.requestMIDIAccess = function () {
        return handlers.rhingMIDI.postMessage('start').then(function (list) {
          setInputs(list, true);
          return access;
        });
      };
    })();
    """#
}

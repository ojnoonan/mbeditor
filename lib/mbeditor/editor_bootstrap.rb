# frozen_string_literal: true

require "erb"

module Mbeditor
  # Generates the inline bootstrap JavaScript shared by the standard editor
  # layout (app/views/layouts/mbeditor/application.html.erb) and the
  # pending-migrations fallback shell (Mbeditor::Rack::HandlePendingMigrations).
  # Both pages must boot the editor identically; keeping the script bodies here
  # is what stops the two copies drifting apart.
  module EditorBootstrap
    module_function

    # Early <script> body — must run before the deferred vendor scripts so the
    # host app's React can be snapshotted and restored later.
    def setup_js(base)
      <<~JS
        window.MBEDITOR_BASE_PATH = #{js(base)};
        // Snapshot any React the host app may already have before our deferred scripts run.
        window._mbeditorHostReact    = window.React;
        window._mbeditorHostReactDOM = window.ReactDOM;
        // Set by DOMContentLoaded, which fires after all deferred scripts have executed.
        window._mbeditorDOMReady = false;
        document.addEventListener('DOMContentLoaded', function() { window._mbeditorDOMReady = true; }, { once: true });
      JS
    end

    # Main <script> body — Monaco worker wiring, lazy Prettier/monaco-vim
    # loaders, and the deferred app + Monaco bundle boot (ADR 0002).
    def boot_js(base:, prettier_script_urls:, application_js_url:)
      <<~JS
        window.MonacoEnvironment = {
          getWorker: function(_workerId, label) {
            var base = (window.MBEDITOR_BASE_PATH || '') + '/monaco-editor/';
            var file = 'editor.worker.js';
            if (label === 'json') file = 'json.worker.js';
            else if (label === 'css' || label === 'scss' || label === 'less') file = 'css.worker.js';
            else if (label === 'html' || label === 'handlebars' || label === 'razor') file = 'html.worker.js';
            else if (label === 'typescript' || label === 'javascript') file = 'ts.worker.js';
            else if (label === 'yaml') file = 'yaml.worker.js';
            return new Worker(base + file);
          }
        };

        // Hide window.define before deferred vendor scripts (React, ReactDOM, etc.) execute
        // so their UMD wrappers set window globals instead of registering as AMD modules.
        // Prettier is loaded lazily on first Format action via window.loadPrettierPlugins().
        (function() {
          var _define = window.define;
          window.define = undefined;

          // Expose lazy Prettier loader — called on first Format action.
          // Temporarily hides window.define so Prettier's UMD wrapper sets
          // window.prettier / window.prettierPlugins instead of using AMD.
          var prettierScripts = #{js(prettier_script_urls)};

          window.loadPrettierPlugins = function() {
            if (window._prettierLoadPromise) return window._prettierLoadPromise;
            var promise = new Promise(function(resolve, reject) {
              var savedDefine = window.define;
              window.define = undefined;
              var pending = prettierScripts.length;
              var failed = null;
              // Restore window.define only once every script has settled: an
              // early restore let a sibling still in flight register as an AMD
              // module instead of setting its window global.
              function settle() {
                if (--pending > 0) return;
                window.define = savedDefine;
                if (failed) reject(new Error('Failed to load Prettier: ' + failed));
                else resolve();
              }
              prettierScripts.forEach(function(src) {
                var s = document.createElement('script');
                s.src = src;
                s.onload = settle;
                s.onerror = function() { failed = failed || src; settle(); };
                document.head.appendChild(s);
              });
            });
            window._prettierLoadPromise = promise;
            // Clear the cached promise so the next Format action retries the
            // load; caching a rejection disabled Format for the whole session.
            promise.catch(function() { window._prettierLoadPromise = null; });
            return promise;
          };

          // Lazy-load monaco-vim on first use. Drop-in for the old AMD
          // `require(['monaco-vim'], cb)`: invokes cb(window.MonacoVim) once ready.
          // The UMD's browser branch binds to the window.monaco set by the bundle.
          window.loadMonacoVim = function(cb) {
            if (window.MonacoVim) { cb(window.MonacoVim); return; }
            if (!window._monacoVimPromise) {
              window._monacoVimPromise = new Promise(function(resolve, reject) {
                var s = document.createElement('script');
                s.src = #{js("#{base}/monaco-editor/monaco-vim.js")};
                s.onload = resolve;
                s.onerror = function() { reject(new Error('Failed to load monaco-vim')); };
                document.head.appendChild(s);
              });
            }
            window._monacoVimPromise.then(function() { cb(window.MonacoVim); }, function(err) {
              // Clear the cached promise so the next vim-mode toggle retries the load.
              window._monacoVimPromise = null;
              console.error('Mbeditor: ' + err.message);
            });
          };

          // Lazy-load monaco-yaml + the OpenAPI schemas on the first OpenAPI
          // file: cb(window.MbeditorOpenApi) once ready.
          window.loadOpenApi = function(cb) {
            if (window.MbeditorOpenApi) { cb(window.MbeditorOpenApi); return; }
            if (!window._openApiPromise) {
              window._openApiPromise = new Promise(function(resolve, reject) {
                var s = document.createElement('script');
                s.src = #{js("#{base}/monaco-editor/openapi.js")};
                s.onload = resolve;
                s.onerror = function() { reject(new Error('Failed to load OpenAPI support')); };
                document.head.appendChild(s);
              });
            }
            window._openApiPromise.then(function() { cb(window.MbeditorOpenApi); }, function(err) {
              window._openApiPromise = null;
              console.error('Mbeditor: ' + err.message);
            });
          };

          // Deferred vendor scripts (React, ReactDOM, etc.) run before DOMContentLoaded.
          // Restoring window.define before they execute would cause them to register
          // as AMD modules instead of setting window globals, so wait for DOMContentLoaded first.
          function proceed() {
            // Store mbeditor's React/ReactDOM under a private namespace so the
            // app bundle can use them without touching window.React / window.ReactDOM.
            window.MbeditorRuntime = {
              React:    window.React,
              ReactDOM: window.ReactDOM
            };
            // Restore whatever the host app had before our deferred scripts ran.
            window.React    = window._mbeditorHostReact;
            window.ReactDOM = window._mbeditorHostReactDOM;

            window.define = _define;

            // Expose a promise that resolves when Monaco finishes loading.
            // EditorPanel awaits this before calling monaco.editor.create().
            var _monacoResolve;
            window.__monacoReady = new Promise(function(resolve) { _monacoResolve = resolve; });

            // Load application.js immediately — React mounts before Monaco is ready.
            // EditorPanel will show a skeleton until window.__monacoReady resolves.
            var appScript = document.createElement('script');
            appScript.src = #{js(application_js_url)};
            appScript.onload = function() {
              var root = document.getElementById('mbeditor-root');
              var _R  = window.MbeditorRuntime.React;
              var _RD = window.MbeditorRuntime.ReactDOM;
              if (window.MbeditorApp && _R && _RD) {
                _RD.render(_R.createElement(window.MbeditorApp), root);
              } else {
                console.error("Failed to mount: MbeditorApp or MbeditorRuntime is undefined.");
              }
            };
            appScript.onerror = function() {
              console.error('Mbeditor: failed to load application.js');
              document.getElementById('mbeditor-root').innerHTML = '<div style="padding:2rem;font-family:sans-serif;color:#c00">Editor failed to load. Please refresh the page.</div>';
            };
            document.body.appendChild(appScript);

            // Load Monaco in parallel — the bundle is an IIFE that sets window.monaco.
            var monacoScript = document.createElement('script');
            monacoScript.src = #{js("#{base}/monaco-editor/monaco.js")};
            monacoScript.onload = function() {
              // Register custom themes from the vendored bundle
              if (window.MBEDITOR_CUSTOM_THEMES && window.monaco) {
                Object.keys(window.MBEDITOR_CUSTOM_THEMES).forEach(function(id) {
                  window.monaco.editor.defineTheme(id, window.MBEDITOR_CUSTOM_THEMES[id]);
                });
              }
              // Every theme is re-defined here in one pass (inherit:true keeps the
              // rest): whitespace mark colour, highlight defaults, user overrides.
              // They have to be theme colours, not CSS: the SVG whitespace
              // renderer bakes its colour in, and Monaco paints the rest itself.
              // Monaco's own highlight defaults are grey and sit within 1.2:1 of
              // each other, so each theme gets word/selection-highlight/find
              // tints from its accent hue: [hue, word alpha, line highlight].
              var HL = {
                'vs-dark': ['#4fc1ff', '73'], 'vs': ['#0b6bcb', '80'],
                'dracula': ['#bd93f9', '66', '#303242'], 'night-owl': ['#7fdbca', '66'],
                'monokai': ['#a6e22e', '55'], 'nord': ['#88c0d0', '66'],
                'github-dark': ['#79b8ff', '8c'], 'tomorrow-night': ['#81a2be', '66'],
                'github-light': ['#0366d6', '80']
              };
              // Pickers are opaque, so word and find colours get a fixed alpha to
              // stay translucent over the selection and text beneath.
              window.MBEDITOR_applyThemeColors = function(prefs) {
                if (!window.monaco) return;
                prefs = prefs || {};
                var wsLight = { 'vs': 1, 'hc-light': 1 };
                var baseOf = function(id) { var t = window.MBEDITOR_CUSTOM_THEMES && window.MBEDITOR_CUSTOM_THEMES[id]; return t ? t.base : id; };
                ['vs', 'vs-dark', 'hc-black', 'hc-light'].concat(Object.keys(window.MBEDITOR_CUSTOM_THEMES || {})).forEach(function(id) {
                  var def = Object.assign({ base: baseOf(id), inherit: true, rules: [] }, window.MBEDITOR_CUSTOM_THEMES && window.MBEDITOR_CUSTOM_THEMES[id]);
                  var light = wsLight[def.base];
                  var c = { 'editorWhitespace.foreground': prefs.whitespaceHighContrast === true ? (light ? '#2b2f36' : '#e6e9ef') : (light ? '#a0a4ab' : '#6b717d') };
                  var h = HL[id];
                  if (h) {
                    var amber = light ? '#e8a200' : '#ffb454';
                    c['editor.wordHighlightBackground'] = h[0] + h[1];
                    c['editor.wordHighlightStrongBackground'] = h[0] + h[1];
                    c['editor.selectionHighlightBackground'] = h[0] + '38';
                    c['editor.findMatchHighlightBackground'] = amber + '80';
                    if (h[2]) c['editor.lineHighlightBackground'] = h[2];
                  }
                  if (prefs.lineHighlightColor) c['editor.lineHighlightBackground'] = prefs.lineHighlightColor;
                  if (prefs.selectionColor) c['editor.selectionBackground'] = prefs.selectionColor;
                  if (prefs.wordHighlightColor) {
                    c['editor.wordHighlightBackground'] = prefs.wordHighlightColor + '80';
                    c['editor.wordHighlightStrongBackground'] = prefs.wordHighlightColor + '80';
                  }
                  if (prefs.findMatchColor) c['editor.findMatchHighlightBackground'] = prefs.findMatchColor + '99';
                  def.colors = Object.assign({}, def.colors, c);
                  window.monaco.editor.defineTheme(id, def);
                });
              };
              window.MBEDITOR_applyThemeColors({});
              _monacoResolve();
            };
            monacoScript.onerror = function() {
              console.error('Mbeditor: failed to load Monaco bundle');
              document.getElementById('mbeditor-root').innerHTML = '<div style="padding:2rem;font-family:sans-serif;color:#c00">Editor failed to load. Please refresh the page.</div>';
            };
            document.body.appendChild(monacoScript);
          }

          if (window._mbeditorDOMReady) {
            proceed();
          } else {
            document.addEventListener('DOMContentLoaded', proceed, { once: true });
          }
        })();
      JS
    end

    # JSON-encode a value for direct embedding inside an inline <script>,
    # escaping the characters that could terminate the script element.
    def js(value)
      ERB::Util.json_escape(value.to_json)
    end
  end
end

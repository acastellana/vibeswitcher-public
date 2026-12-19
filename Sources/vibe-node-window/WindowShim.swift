import Foundation

/// The script the web view runs before the page's own, in the node's page's main frame only: the window's stand-in for the
/// page's lasting-key store (`WebApp/js/lasting.js` takes `globalThis.__vibeWindowLasting` when it is there). Every call goes
/// to the app (`vibeWindow`), which answers only this frame and signs only for its own key and the node's own origin; the
/// page's own words for either are never read. It makes and keeps no key: the window pairs itself, from the app.
enum WindowShim {
    static let name = "vibeWindow"
    static let source = """
    (() => {
      const ask = (message) => window.webkit.messageHandlers.vibeWindow.postMessage(message);
      const checked = (answer) => { if (answer && answer.error) throw new Error(answer.error); return answer; };
      const store = {
        async load() { try { const answer = checked(await ask({ op: 'load' })); return answer && answer.id ? { id: answer.id } : null; } catch (_) { return null; } },
        async make() { throw new Error('the window pairs itself'); },
        async keep() { throw new Error('the window pairs itself'); },
        async forget() { try { await ask({ op: 'forget' }); } catch (_) { /* nothing kept */ } },
        async proof(record) { return checked(await ask({ op: 'proof', id: record && record.id })); },
      };
      Object.defineProperty(globalThis, '__vibeWindowLasting', { value: Object.freeze(store), writable: false, configurable: false });
    })();
    """
}

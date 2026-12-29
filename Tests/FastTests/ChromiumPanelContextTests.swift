import JavaScriptCore
import Testing
@testable import Fast

struct ChromiumPanelContextTests {
    @Test func onlyThePanelOriginHasNoCurrentTab() throws {
        let id = "abcdefghijklmnopabcdefghijklmnop"
        let script = try #require(ChromiumScripts.panelScript(extensionID: id))
        #expect(script.mainOnly && !script.atEnd)
        #expect(ChromiumScripts.panelScript(extensionID: "not-an-id") == nil)
        for host in [id, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"] {
            let context = try #require(JSContext())
            context.evaluateScript("""
            const location = {protocol: 'chrome-extension:', hostname: '\(host)'};
            const queueMicrotask = f => Promise.resolve().then(f);
            globalThis.chrome = {runtime: {id: location.hostname}, tabs: {
              getCurrent: f => f ? f(42) : Promise.resolve(42)
            }};
            (() => { \(script.source) })();
            var promise, callback;
            chrome.tabs.getCurrent().then(t => { promise = t ?? null; });
            chrome.tabs.getCurrent(t => { callback = t ?? null; });
            """)
            #expect(context.exception == nil)
            let expected = host == id ? "[null,null]" : "[42,42]"
            #expect(context.evaluateScript("JSON.stringify([promise, callback])")?.toString() == expected)
            #expect(context.evaluateScript("promise !== undefined && callback !== undefined")?.toBool() == true)
        }
    }

    @Test func hiddenTabUpdatesCannotReplaceTheSitesAction() throws {
        let context = try #require(JSContext())
        context.evaluateScript("""
        const event = () => {
          const set = new Set();
          return {addListener: f => set.add(f), removeListener: f => set.delete(f),
                  hasListener: f => set.has(f), emit: arg => [...set].map(f => f(arg))};
        };
        const writes = [];
        const chrome = {tabs: {onActivated: event(), onUpdated: event()},
                        action: {setPopup: d => writes.push([d.tabId, d.popup])}};
        \(ChromiumSimilarwebPopup.source)
        const {onActivated, onUpdated} = chrome.tabs;
        const choose = async info => {
          const id = info.tabId ?? info;
          await Promise.resolve();
          if (id === 2) throw Error('closed');
          chrome.action.setPopup({popup: id === 3 ? 'unsupported' : ''});
        };
        onActivated.addListener(choose);
        onUpdated.addListener(choose);
        onActivated.emit({tabId: 1});
        onUpdated.emit(2);
        onUpdated.emit(3);
        """)
        #expect(context.exception == nil)
        #expect(context.evaluateScript("JSON.stringify(writes)")?.toString() == #"[[1,""],[3,"unsupported"]]"#)
        #expect(context.evaluateScript("onUpdated.hasListener(choose)")?.toBool() == true)
        context.evaluateScript("onUpdated.removeListener(choose)")
        #expect(context.evaluateScript("onUpdated.hasListener(choose)")?.toBool() == false)
    }
}

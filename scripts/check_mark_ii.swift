// Run from macOS with swift scripts/check_mark_ii.swift
import AppKit
import WebKit

let app = NSApplication.shared
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let docs = root.appendingPathComponent("docs")
let config = WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1480, height: 1120), configuration: config)
let window = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
window.contentView = web
let suite = #"""
const stop = message => { throw new Error(view+' / '+locale+' / '+state.page+' / '+message); };
const check = (condition, message) => { if (!condition) stop(message); };
const find = selector => one(selector,bodies.find(b=>!b.hidden)) || stop('Missing '+selector);
const tap = selector => {
  const button = find(selector);
  check(button.offsetWidth && !button.disabled && !button.closest('[inert]'),'Unavailable '+selector);
  button.click();
};
const inside = (selector,parent) => {
  const rect = find(selector).getBoundingClientRect(), outer = find(parent).getBoundingClientRect();
  check(rect.width && rect.left>=outer.left-1 && rect.right<=outer.right+1 &&
        rect.top>=outer.top-1 && rect.bottom<=outer.bottom+1, 'Clipped '+selector);
};
const twoDigits = n=>String(n).padStart(2,'0');
const countLabel = (n,total)=>twoDigits(n)+' / '+twoDigits(total);
const settle = async predicate => {
  const end = Date.now()+4000;
  while (!predicate() && Date.now()<end) await new Promise(resolve=>setTimeout(resolve,40));
  check(predicate(),'Timed out');
};
state.sound = false;
if (scene==='mono') {
  check(view==='se' && locale==='en' && state.phase==='empty','SE initial state');
  tap('[data-action=insert]');
  check(state.phase==='wind' && state.used===1,'First load');
  tap('.wheel'); tap('.release'); await settle(()=>state.phase==='wind');
  check(state.saved===1,'First shot');
  return 'SE loading and first shot passed';
}
if (scene==='rewind') {
  check(state.phase==='full' && state.saved===12 && !state.waiting.length,'Full roll setup');
  tap('.release');
  check(!find('.camera .filmNote').hidden && state.shots.length===12,'Full roll hint');
  const crank=find('.crank');
  for(let i=0;i<12;i++) crank.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight'}));
  check(state.phase==='empty' && state.waiting[0].count===12,'Rewind');
  tap('.box'); tap('[data-action=send]'); tap('[data-action=expedite]');
  check(ticketsLeft()===0 && find('[data-action=collect]').offsetWidth,'Darkroom pickup');
  return 'Rewind and darkroom passed';
}
check(scene==='camera','Unexpected launch');
// Measure the settled layout, including the darkroom drawer after it slides up.
const style=document.createElement('style');
style.textContent='* { animation:none!important; transition:none!important }';
document.head.append(style);
const layouts=['standard','se','pro','outer','open','desk','wide','tall'];
for (const layout of layouts) {
  for (const lang of localeCodes) {
    state=fresh();
    state.sound=false;
    choose(layout);
    switchLanguage(lang);
    for (const selector of ['.book','.box','.latch','.release','.wheel']) inside(selector,'.screen');
    tap('.latch');
    check(!state.sheet && state.saved===6 && !find('.camera .filmNote').hidden,'Strict unloading');
    tap('.box'); tap('.panel .closeLever');
    const roll=makeRoll('portra',[...state.shots,state.shots[0]]);
    state.rolls.unshift(roll);
    tap('.book'); tap('.panel .settingsKnob'); tap('.panel .closeLever');
    tap('.negativeCell[data-value="3"]');
    tap('[data-slot="1"]');
    check(currentPrint().slot===1,'Right frame selection');
    tap('.zoom'); tap('.prev'); tap('.back');
    check(currentPrint().slot===1,'Same spread selection');
    tap('.zoom');
    for (const index of [3,4,5,6]) {
      if(index>3) tap('.next');
      check(find('.pages span').textContent===countLabel(index+1,7),'Frame count');
      check(currentPrint().images[0]===roll.pairs[Math.floor(index/2)][index%2],'Wrong export target');
    }
    check(find('.next').disabled,'Last frame');
    tap('.back');
    check(find('.pages span').textContent===countLabel(4,4) && find('[data-slot="1"]').hidden,'Odd frame');
    tap('.prev');
    check(currentPrint().slot===null,'Selection carried to another page');
    tap('[data-slot="1"]'); tap('.exportPage');
    for(const ratio of [19/35,3/4]) {
      if(ratio===3/4) tap('[data-value=printBorder]');
      const print=find('.exportImage');
      await one('img',print).decode();
      check(Math.abs(print.offsetWidth-print.offsetHeight*ratio)<2,'Single frame ratio');
      inside('.exportImage','.drawer');
    }
    tap('.dismiss');
    check(roll.saved.size===0,'Cancelled export');
    go('camera');
    Object.assign(state,{saved:0,shots:[],waiting:[],rolls:[],phase:'empty',used:0});
    render();
    tap('.release');
    inside('.camera .filmNote','.rim');
    for (const entry of ['.book','.box']) {
      tap(entry); inside('.emptyArchive button','.screen');
      tap('.emptyArchive button'); check(state.page==='load','First roll link');
      go('camera');
    }
    tap('.latch');tap('[data-action=insert]');tap('.latch');
    check(state.phase==='wind' && !state.sheet && state.used===1,'Strict new roll');
    tap('.wheel');check(state.phase==='ready','Advance');
  }
}
return layouts.length+' layouts × '+localeCodes.length+' languages passed';
"""#

final class Check: NSObject, WKNavigationDelegate {
    var scenes = ["mono", "rewind", "camera"]
    func next() {
        guard !scenes.isEmpty else { exit(0) }
        let scene = scenes.removeFirst()
        let options = scene == "mono" ? "view=se&lang=en" : "view=standard&lang=zh-Hans"
        let url = URL(string: "mark-ii.html?review=\(scene)&\(options)#\(scene)", relativeTo: docs.appendingPathComponent("", isDirectory: true))!
        web.loadFileURL(url.absoluteURL, allowingReadAccessTo: docs)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.callAsyncJavaScript(suite, arguments: [:], in: nil, in: .page) { result in
            switch result {
            case .success(let report):
                print(report ?? "")
                self.next()
            case .failure(let error):
                print((error as NSError).userInfo)
                exit(1)
            }
        }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        print(error)
        exit(1)
    }
}
let check = Check()
web.navigationDelegate = check
check.next()
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("Timed out checking Mark II"); exit(1) }
app.run()

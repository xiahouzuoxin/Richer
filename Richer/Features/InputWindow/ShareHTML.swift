import Foundation
import JavaScriptCore

// Export only. A fresh, thread-confined context has no web view, native bridge or network.
final class ShareHTML: NSObject {
    private static func script(_ name:String) throws -> String {
        guard let url = Bundle(for:ShareHTML.self).url(forResource:name,withExtension:"txt") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf:url,encoding:.utf8)
    }

    static func render(_ lines:[ChatExcerpt.Line],size:Int) throws -> String {
        guard let js = JSContext() else { throw CocoaError(.fileWriteUnknown) }
        js.evaluateScript(try script("markdown-it.min"))
        if lines.contains(where:{ !$0.user && (MathText.possible($0.text) ||
            $0.text.range(of:#"(?im)^[ \t]*(?:`{3,}|~{3,})[ \t]*(?:math|latex|tex)[ \t]*$"#,options:.regularExpression) != nil) }) {
            js.evaluateScript(try script("katex.min"))
        }
        guard let render = js.evaluateScript(renderer), js.exception == nil else { throw CocoaError(.fileReadCorruptFile) }
        var body = ""
        for line in lines {
            // Message text is a value, never interpolated into executable code.
            guard let result = render.call(withArguments:[line.text,line.user,line.label,String(localized:"Link not included")]),
                  result.isString, js.exception == nil, let html = result.toString() else {
                throw CocoaError(.fileWriteUnknown)
            }
            body += html
        }
        let pixels = min(24,max(14,size+3))
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <meta name="viewport" content="width=device-width,initial-scale=1"><title>Richer</title>
        <style>
        :root{color-scheme:light dark;--line:#8391a644;--tint:#6688bc16}
        body{margin:auto;max-width:46em;padding:2vw 5vw 5vw;color:CanvasText;background:Canvas;overflow-wrap:anywhere;font:\(pixels)px/1.7 system-ui,-apple-system,"PingFang SC",sans-serif}
        article{margin:2em 0}header{opacity:.68;font-size:.85em;font-weight:600;margin-bottom:.45em}
        .question{margin-left:auto;width:fit-content;max-width:90%;padding:.7em 1em;border-radius:1em;background:var(--tint)}
        .question div{white-space:pre-wrap}h1,h2,h3,h4{line-height:1.35;margin:1.4em 0 .55em}h1{font-size:1.55em}h2{font-size:1.35em}h3{font-size:1.18em}
        p{margin:.7em 0}hr{border:0;border-top:1px solid var(--line);margin:1.5em 0}
        pre,code{font: .92em/1.55 ui-monospace,"SFMono-Regular",Menlo,monospace;background:var(--tint);border-radius:.35em}
        pre{padding:1em;overflow:auto}pre code{font:inherit;background:none}blockquote{margin:1em 0;padding-left:1em;border-left:3px solid var(--line)}
        table{display:block;overflow:auto;border-collapse:collapse}th,td{padding:.5em .8em;border:1px solid var(--line);min-width:4em}th{background:var(--tint)}
        .equation{overflow:auto;padding:.6em 0}math{font-size:1.12em}math[display=block]{margin:auto;width:max-content}
        .local{opacity:.7;font-size:.9em}
        </style></head><body>\(body)</body></html>
        """
    }

    // markdown-it 14.1.1 and KaTeX 0.16.47, upstream dist/*.min.js with bundled licenses.
    private static let renderer = #"""
    (() => {
      const md = markdownit({html:false,breaks:true});
      const escape = md.utils.escapeHtml;
      // Consume even local links so a file path never becomes a clickable URL.
      md.validateLink = () => true;
      md.renderer.rules.image = (ts,i) => escape(ts[i].content);
      md.renderer.rules.link_open = (ts,i,o,env) => {
        const url=ts[i].attrGet('href') || '';
        env.external=/^https?:\/\/[^/]/i.test(url);
        return env.external ? '<a rel="noreferrer noopener" href="'+escape(url)+'">' : '<span>';
      };
      md.renderer.rules.link_close = (ts,i,o,env) => env.external ? '</a>' :
        '</span> <small class="local">('+escape(env.omitted)+')</small>';
      function formula(source,block) {
        try {
          if (source.length > 2048) throw Error();
          const result = katex.renderToString(source,{displayMode:block,output:'mathml',
            trust:false,strict:'ignore',maxSize:30,maxExpand:300,throwOnError:true});
          return block ? '<div class="equation">'+result+'</div>' : result;
        } catch (_) { return '<code>'+escape(source)+'</code>'; }
      }
      // Tokenize before Markdown consumes TeX escapes. Fenced and inline code stay literal.
      md.block.ruler.before('fence','equation',(s,n,end,silent)=>{
        const start = s.bMarks[n]+s.tShift[n], mark = s.src.slice(start,start+2);
        if ((mark!=='\\[' && mark!=='$$') || s.sCount[n]-s.blkIndent>=4) return false;
        const close = mark==='$$' ? mark : '\\]';
        for(let j=n;j<end && s.eMarks[j]-start<=2060;j++){
          const line = s.src.slice(s.bMarks[j],s.eMarks[j]).trimEnd();
          if(!line.endsWith(close) || (j===n && line.trim()===mark)) continue;
          if(silent) return true;
          const token=s.push('equation','',0);
          token.content=s.src.slice(start+2,s.eMarks[j]).trimEnd().slice(0,-2).trim();
          s.line=j+1;
          return true;
        }
        return false;
      },{alt:['paragraph','reference','blockquote','list']});
      md.inline.ruler.before('escape','formula',(s,silent)=>{
        const start=s.pos, a=s.src[start];
        if(a!=='\\' && a!=='$') return false;
        const pair=s.src.slice(start,start+2);
        const close=pair==='\\('?'\\)':pair==='\\['?'\\]':pair==='$$'?'$$':a==='$'?'$':null;
        if(!close) return false;
        const first=start+close.length;
        const end=s.src.slice(first,Math.min(s.posMax,first+2050)).indexOf(close);
        if(end<1) return false;
        const source=s.src.slice(first,first+end);
        if(close==='$' && (/^\s|\s$/.test(source)||!/[a-zA-Z\\^_]/.test(source))) return false;
        if(!silent) s.push('formula','',0).content=source;
        s.pos=first+end+close.length;
        return true;
      });
      md.renderer.rules.equation=(ts,i)=>formula(ts[i].content,true);
      md.renderer.rules.formula=(ts,i)=>formula(ts[i].content,false);
      const fence=md.renderer.rules.fence;
      md.renderer.rules.fence=(ts,i,...rest)=> /^(math|latex|tex)$/i.test(ts[i].info.trim())
        ? formula(ts[i].content.trim(),true) : fence(ts,i,...rest);
      return (text,user,label,omitted)=>'<article class="'+(user?'question':'answer')+'"><header>'+
        escape(label)+'</header>'+(user?'<div>'+escape(text)+'</div>':md.render(text,{omitted}))+'</article>';
    })()
    """#
}

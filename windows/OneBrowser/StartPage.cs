using System.Net;
using OneBrowser.Core.Blocking;

namespace OneBrowser;

/// <summary>The app's own pages: the new tab page, the HTTPS Only page and the dangerous-site warning. No network loads.</summary>
internal static class StartPage
{
    private const string Style = """
        <style>
        :root{color-scheme:light dark;--lagoon:#0B6E77}
        body{font-family:"Segoe UI Variable","Segoe UI",sans-serif;margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:Canvas;color:CanvasText}
        main{width:min(640px,90vw);text-align:center}
        h1{font-weight:600;font-size:28px;margin:0 0 6px}
        p{opacity:.75;line-height:1.5}
        form{margin-top:24px}
        input{width:100%;box-sizing:border-box;font-size:17px;padding:12px 16px;border-radius:24px;border:1px solid color-mix(in srgb,CanvasText 25%,transparent);background:Field;color:FieldText;outline:none}
        input:focus{border-color:var(--lagoon);box-shadow:0 0 0 2px color-mix(in srgb,var(--lagoon) 35%,transparent)}
        button{margin-top:18px;font-size:15px;padding:10px 18px;border-radius:8px;border:0;background:var(--lagoon);color:white;cursor:pointer}
        .private body,.private{background:#1d1530;color:#eee}
        </style>
        """;

    public static string Html(bool isPrivate)
    {
        var heading = isPrivate ? "Private tab" : "One Browser";
        var text = isPrivate
            ? "Nothing from this tab is kept: no history, cookies or site data once it closes. It shares nothing with your other tabs."
            : "Ads and trackers are blocked. Search or type an address.";
        return $$"""
            <!doctype html><html class="{{(isPrivate ? "private" : "")}}"><head><meta charset="utf-8"><title>{{heading}}</title>{{Style}}</head>
            <body><main><h1>{{heading}}</h1><p>{{text}}</p>
            <form id="f"><input id="q" autofocus placeholder="Search or type an address" autocomplete="off"></form></main>
            <script>
            document.getElementById('f').addEventListener('submit',function(e){e.preventDefault();var v=document.getElementById('q').value.trim();if(v)chrome.webview.postMessage('open:'+v);});
            </script></body></html>
            """;
    }

    public static string NoHttpsHtml(string httpUrl)
    {
        var host = WebUtility.HtmlEncode(new Uri(httpUrl).Host);
        return $$"""
            <!doctype html><html><head><meta charset="utf-8"><title>{{host}} has no secure version</title>{{Style}}</head>
            <body><main><h1>This site doesn't support HTTPS</h1>
            <p>HTTPS Only is on, and {{host}} didn't answer a secure connection. If you continue, people on your network can see and change what you send and get from this site.</p>
            <button id="go">Continue to {{host}}</button></main>
            <script>
            document.getElementById('go').addEventListener('click',function(){chrome.webview.postMessage('http-ok:'+{{Js.String(httpUrl)}});});
            </script></body></html>
            """;
    }

    /// <summary>Shown instead of a page on the phishing and malware list, like DangerousSitePage.kt on Android.</summary>
    public static string DangerHtml(string url)
    {
        var host = WebUtility.HtmlEncode(new Uri(url).Host);
        return $$"""
            <!doctype html><html><head><meta charset="utf-8"><title>Dangerous site</title>{{Style}}
            <style>.danger{background:#a4262c}.quiet{background:transparent;color:CanvasText;text-decoration:underline}</style></head>
            <body><main><h1>{{host}} may be dangerous</h1>
            <p>This site is on a public list of phishing and malware sites. It may try to steal your passwords or card details, or install harmful software. One Browser checked this on your computer; the address wasn't sent anywhere.</p>
            <button id="back" class="danger">Go back to safety</button><br>
            <button id="go" class="quiet">Continue anyway</button></main>
            <script>
            document.getElementById('back').addEventListener('click',function(){chrome.webview.postMessage('danger-back');});
            document.getElementById('go').addEventListener('click',function(){chrome.webview.postMessage('danger-ok:'+{{Js.String(url)}});});
            </script></body></html>
            """;
    }

    /// <summary>A plain message in place of a page, for problems that stop browsing.</summary>
    public static string MessageHtml(string title, string text)
    {
        var t = WebUtility.HtmlEncode(title);
        return $$"""
            <!doctype html><html><head><meta charset="utf-8"><title>{{t}}</title>{{Style}}</head>
            <body><main><h1>{{t}}</h1><p>{{WebUtility.HtmlEncode(text)}}</p></main></body></html>
            """;
    }
}

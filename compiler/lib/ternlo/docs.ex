defmodule Ternlo.Docs do
  @moduledoc "Searchable, self-contained HTML from checked public declarations and doc comments."
  def generate(root, out, modules \\ :all) do
    case Ternlo.Workspace.analyze(root) do
      {:ok, index} ->
        groups =
          index.defs
          |> Map.values()
          |> Enum.filter(&(&1.public and &1.kind != :property))
          |> Enum.filter(&(modules == :all or &1.mod in modules))
          |> Enum.group_by(& &1.mod)
          |> Enum.sort()

        if groups == [], do: Mix.raise("No public declarations to document")
        File.mkdir_p!(out)
        file = Path.join(out, "index.html")

        if match?({:ok, %{type: t}} when t != :regular, File.lstat(file)),
          do: Mix.raise("Invalid documentation output")

        File.write!(file, render(groups, root, index.sources))
        IO.puts("Wrote #{file}")

      {:error, path, ds} ->
        Ternlo.CLI.errors(ds, path)
        Mix.raise("Cannot document an invalid project")
    end
  end

  defp escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end

  defp render(groups, root, sources) do
    links = Enum.map(groups, fn {mod, _} -> ~s(<a href="##{escape(mod)}">#{escape(mod)}</a>) end)

    body =
      for {mod, items} <- groups do
        cards =
          for item <- Enum.sort_by(items, & &1.name) do
            location =
              if item.path do
                line =
                  binary_part(sources[item.path] || File.read!(item.path), 0, item.start)
                  |> String.split("\n")
                  |> length()

                "#{Path.relative_to(item.path, root)} · L#{line}"
              else
                "Built-in"
              end

            """
            <article id="#{escape(mod)}.#{escape(item.name)}">
              <small>#{item.kind} &nbsp; · &nbsp; #{escape(location)}</small>
              <h3><a href="##{escape(mod)}.#{escape(item.name)}">#{escape(item.name)}</a></h3>
              <pre>#{escape(item.sig)}</pre><p>#{escape(item.doc)}</p>
            </article>
            """
          end

        ["<section id=\"", escape(mod), "\"><h2>", escape(mod), "</h2>", cards, "</section>"]
      end

    """
    <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Ternlo · #{escape(Path.basename(root))} API</title>
    <style>
    *{box-sizing:border-box}body{margin:auto;max-width:1140px;font:16px/1.6 system-ui;color:#192e39;background:#f7faf9}
    main{display:grid;grid-template-columns:230px 1fr;gap:40px;padding:36px}aside{position:sticky;top:36px;align-self:start;max-height:90vh;overflow:auto}
    header{font-size:24px;font-weight:bold;letter-spacing:-1px}a{color:#06645a;text-decoration:none}a:hover{text-decoration:underline}
    nav a{display:block;font:15px monospace;padding:7px 0}input{margin:20px 0;padding:12px;width:100%;font-size:16px;border:1px solid #9aaead;border-radius:6px}
    h1,h2,h3{margin:0 0 12px;letter-spacing:-.03em}section{margin:24px 0 45px}article{background:white;border:1px solid #d6e2df;border-radius:9px;padding:20px;margin:14px 0}
    small{color:#526569}pre{font:14px/1.6 monospace;background:#edf5f3;padding:14px;white-space:pre-wrap;overflow-wrap:anywhere}
    p{white-space:pre-wrap;margin-bottom:0}article:target{border-color:#04846b}div{min-width:0}
    @media(max-width:720px){main{display:block;padding:18px}aside{position:static}nav a{display:inline-block;margin-right:10px}}
    </style><main><aside><header>Ternlo / API</header>
    <input type="search" aria-label="Search API" placeholder="Search API"><nav>#{links}</nav></aside>
    <div><h1>#{escape(Path.basename(root))}</h1><small>Offline reference · #{length(groups)} modules</small>#{body}<p id="empty" hidden>No matching declarations.</p></div></main>
    <script>
    const search=document.querySelector('input');
    search.oninput=()=>{const q=search.value.toLowerCase().trim();
    for(const s of document.querySelectorAll('section')){
      for(const a of s.querySelectorAll('article'))a.hidden=!(s.id+' '+a.textContent).toLowerCase().includes(q);
      s.hidden=!s.querySelector('article:not([hidden])');
    }
    document.querySelector('#empty').hidden=!!document.querySelector('section:not([hidden])')};
    </script></html>
    """
  end
end

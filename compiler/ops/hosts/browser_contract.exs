defmodule Ternlo.BrowserContract do
  @moduledoc """
  Browser-v1 contract for reviewed synthetic sources only.
  No listener, deployment profile or caller-provided artifacts.
  """
  alias Ternlo.{Ecosystem, Project, Registry, VM}
  alias Ternlo.Checker.Imports

  @export %{
    name: "handle",
    pure: true,
    optional: [],
    sendable: [],
    parameters: [%{name: "req", type: "BrowserRequest"}, %{name: "deadline", type: "Deadline"}],
    returns: "Result<BrowserReply, ServiceError>"
  }

  # An independent description of the ordered public ABI, not inferred from the candidate.
  @schema [
    {"Method", [Get: [], Post: []]},
    {"InputField",
     [Accept: ["String"], ContentType: ["String"], Origin: ["String"], Cookie: ["String"]]},
    {"BrowserRequest",
     [
       method: "Method",
       path: "Bytes",
       query: "Option<Bytes>",
       selected: "List<InputField>",
       body: "Bytes",
       declared: "Option<Int>",
       target_bytes: "Int",
       header_bytes: "Int",
       active: "Int",
       serial: "Int",
       remaining_ms: "Int"
     ]},
    {"OutputField",
     [
       PrivateNoStore: [],
       RestrictiveCsp: [],
       NoSniff: [],
       Location: ["String"],
       AllowGet: [],
       AllowPost: [],
       AllowBoth: []
     ]},
    {"Entity", [Empty: [], Plain: ["String"], Html: ["String"]]},
    {"BrowserReply", [NoReply: [], Send: ["Int", "List<OutputField>", "Entity"]]}
  ]
  @types Enum.map(@schema, fn
           {"BrowserRequest", fields} ->
             %{
               name: "BrowserRequest",
               fields: Enum.map(fields, fn {n, t} -> %{name: to_string(n), type: t} end)
             }

           {name, variants} ->
             %{
               name: name,
               variants: Enum.map(variants, fn {n, p} -> %{name: to_string(n), payload: p} end)
             }
         end)

  @feedback_export %{@export | returns: "Result<Decision, ServiceError>"}
  @feedback_types @types ++
                    [
                      %{
                        name: "Decision",
                        variants: [
                          %{name: "Respond", payload: ["BrowserReply"]},
                          %{name: "SubmitFeedback", payload: ["String"]}
                        ]
                      }
                    ]

  # Selection fixes the complete root package before reading any artifacts.
  # Never infer a more permissive profile from the workspace contents.
  @browser_sets [["web.app"], ["web.app", "web.helper"]]
  @web_sets [["web.app", "web.http", "web.routes"]]
  @modules %{
    "web.app" => :"web.app",
    "web.helper" => :"web.helper",
    "web.http" => :"web.http",
    "web.routes" => :"web.routes"
  }

  def load_feedback(root, {"browser-feedback-web-v1", digest}, :synthetic_board) do
    load_checked(root, digest, {@feedback_export, @feedback_types}, &decision/2, @web_sets)
  end

  def load_feedback(root, {"browser-feedback-v1", digest}, :synthetic_board) do
    load_checked(root, digest, {@feedback_export, @feedback_types}, &decision/2)
  end

  def load_feedback(_, _, _), do: {:error, :contract}

  defp decision("POST", {:ok, {:SubmitFeedback, text}})
       when is_binary(text) and byte_size(text) <= 480,
       do: {:submit, text}

  defp decision("POST", {:ok, {:Respond, {:Send, code, _, _}}}) when code < 400,
    do: {:error, :invalid_response}

  defp decision(method, {:ok, {:Respond, response}}), do: reply(method, {:ok, response})
  defp decision(method, {:error, _} = error), do: reply(method, error)
  defp decision(_, _), do: {:error, :invalid_response}

  def prepare(root, selection) do
    with {:ok, artifacts} <- checked(root, selection) do
      {:ok, fn request -> call(artifacts, request) end}
    end
  end

  # Once per disposable VM. Verify the entire closed module set before loading.
  def load(root, {"browser-v1", digest}),
    do: load_checked(root, digest, {@export, @types}, &reply/2)

  def load(_, _), do: {:error, :contract}

  defp load_checked(root, digest, schema, validate, sets \\ @browser_sets) do
    with {:ok, artifacts} <- verify(root, digest, schema, sets),
         :ok <-
           :code.atomic_load(
             for a <- artifacts,
                 do: {Map.fetch!(@modules, a.name), ~c"checked-browser", a.beam}
           ) do
      {:ok, &dispatch(&1, &2, &3, validate)}
    else
      _ -> {:error, :contract}
    end
  end

  @tags %{
    "accept" => :Accept,
    "content-type" => :ContentType,
    "cookie" => :Cookie,
    "origin" => :Origin
  }
  defp dispatch(request, until, observer, validate) do
    with {:ok, {verb, path, q, fields, body, len, size, headers, serial, _}} <- input(request) do
      selected = for {key, value} <- fields, do: {Map.fetch!(@tags, key), value}
      method = if verb == "GET", do: :Get, else: :Post
      ms = until - System.monotonic_time(:millisecond)

      if ms > 0 do
        typed =
          {:BrowserRequest, method, path, option(q), selected, body, option(len), size, headers,
           1, serial, ms}

        if observer, do: send(observer, {:dispatch, self()})
        validate.(verb, apply(:"web.app", :handle, [typed, {:deadline, until}]))
      else
        :no_reply
      end
    end
  end

  defp option([]), do: :none
  defp option([value]), do: {:some, value}

  defp checked(root, {"browser-v1", digest}), do: verify(root, digest, {@export, @types})
  defp checked(_, _), do: {:error, :contract}

  defp verify(root, digest, schema, sets \\ @browser_sets) do
    plan = Ecosystem.verify(root)

    with ^digest <- plan.digest,
         [%{origin: "root", modules: names, m: %{"capabilities" => [], "dependencies" => deps}}] <-
           Map.values(plan.all),
         true <- deps == %{} and plan.data["web_inputs"] == %{},
         true <- names in sets,
         true <- Enum.sort(Enum.map(plan.entries, &Imports.name(&1.checked.tree))) == names,
         true <- concrete?(plan.entries),
         {:ok, artifacts} <- Project.compile(plan.entries),
         true <- length(artifacts) == length(plan.entries),
         true <-
           Enum.zip(plan.entries, artifacts)
           |> Enum.all?(fn {entry, artifact} -> verified?(entry, artifact, schema) end) do
      {:ok, artifacts}
    else
      _ -> {:error, :contract}
    end
  end

  defp concrete?(entries) do
    root = Enum.find(entries, &(Imports.name(&1.checked.tree) == "web.app"))

    match?(%{generic: [], witnesses: []}, root.checked.functions["handle"]) and
      Enum.all?(root.checked.tree.fields.items, fn
        %{kind: kind, fields: %{public: true, params: params}}
        when kind in [:record, :variants] ->
          params == []

        _ ->
          true
      end)
  end

  defp verified?(entry, artifact, {export, types}) do
    name = Imports.name(entry.checked.tree)
    manifest = artifact.manifest

    module = Map.fetch!(@modules, name)

    with true <- artifact.name == name and manifest.module == name and manifest.format == 1,
         true <- manifest.source_sha256 == Registry.hash(entry.source),
         true <- manifest.beam_sha256 == Registry.hash(artifact.beam),
         :non_existing <- :code.which(module),
         {:ok, {^module, [exports: exports]}} <- :beam_lib.chunks(artifact.beam, [:exports]) do
      name != "web.app" or
        (manifest.exports == [export] and manifest.types == types and
           {:handle, 2} in exports)
    else
      _ -> false
    end
  end

  # Pass data separately from the fixed runner. Only these constructors cross
  # the boundary. No request value is interpreted as an atom or executable code.
  @runner """
  {Verb,Path,Query,Fields,Body,Length,Target,Headers,Serial,Ms} = Input,
  Option = fun([]) -> none; ([X]) -> {some,X} end,
  Method = case Verb of <<"GET">> -> 'Get'; <<"POST">> -> 'Post' end,
  Tag = fun(<<"accept">>) -> 'Accept'; (<<"content-type">>) -> 'ContentType';
           (<<"origin">>) -> 'Origin'; (<<"cookie">>) -> 'Cookie' end,
  Selected = [{Tag(K),V} || {K,V} <- Fields],
  Request = {'BrowserRequest',Method,Path,Option(Query),Selected,Body,Option(Length),Target,Headers,1,Serial,Ms},
  Result = 'web.app':handle(Request,ternlo_rt:deadline(Ms)),
  io:put_chars(base64:encode(term_to_binary(Result))), halt(0).
  """

  defp call(artifacts, request) do
    with {:ok, input} <- input(request),
         {encoded, 0} <- VM.execute(artifacts, input, @runner),
         {:ok, bytes} <- Base.decode64(encoded) do
      reply(request.method, :erlang.binary_to_term(bytes, [:safe]))
    else
      {:error, :input} -> {:error, :input}
      _ -> {:error, :worker}
    end
  rescue
    ArgumentError -> {:error, :invalid_response}
  end

  defp input(%{serial: serial, remaining_ms: ms} = request)
       when serial in 1..9_223_372_036_854_775_807 and ms in 1..2000 do
    with {:ok, {verb, path, query, fields, body, declared, size, headers}} <- envelope(request) do
      {:ok, {verb, path, query, fields, body, declared, size, headers, serial, ms}}
    end
  end

  defp input(_), do: {:error, :input}

  # Reconciliation revalidates the immutable request without manufacturing
  # a new admission, deadline, or request reference.
  def valid_envelope?(request), do: match?({:ok, _}, envelope(request))

  defp envelope(%{
         method: verb,
         path: "/" <> _ = path,
         query: q,
         selected: fields,
         body: body,
         declared: length,
         header_bytes: headers
       })
       when is_binary(body) and (is_nil(q) or is_binary(q)) and is_list(fields) and
              headers in 1..8192 and length(fields) <= 4 do
    size = byte_size(path) + if(q == nil, do: 0, else: byte_size(q) + 1)

    if size <= 256 and Regex.match?(~r/\A[!-~]+\z/, path) and
         not String.contains?(path, ["?", "#"]) and
         (is_nil(q) or (Regex.match?(~r/\A[!-~]*\z/, q) and not String.contains?(q, "#"))) and
         valid_fields?(fields, headers) and valid_body?(verb, length, body, fields) do
      {:ok, {verb, path, List.wrap(q), fields, body, List.wrap(length), size, headers}}
    else
      {:error, :input}
    end
  end

  defp envelope(_), do: {:error, :input}

  defp valid_fields?(fields, budget) do
    Enum.all?(fields, fn
      {k, v} when k in ~w(accept content-type origin cookie) and is_binary(v) ->
        byte_size(v) <= budget and String.valid?(v) and not Regex.match?(~r/\p{Cc}/u, v)

      _ ->
        false
    end) and Enum.uniq_by(fields, &elem(&1, 0)) == fields and
      Enum.sum(for {k, v} <- fields, do: byte_size(k) + byte_size(v) + 3) + 2 <= budget
  end

  defp valid_body?("GET", n, "", _), do: n in [nil, 0]

  defp valid_body?("POST", n, body, fields) when n in 0..1024 and byte_size(body) == n do
    case List.keyfind(fields, "content-type", 0) do
      {_, media} ->
        Regex.match?(~r/\Aapplication\/x-www-form-urlencoded(?: *; *charset=utf-8)?\z/i, media)

      nil ->
        false
    end
  end

  defp valid_body?(_, _, _, _), do: false

  @defaults [:PrivateNoStore, :RestrictiveCsp, :NoSniff]
  @errors [400, 403, 404, 405, 413, 414, 415, 422, 431, 500, 503, 504]
  defp reply(_, {:ok, :NoReply}), do: :no_reply
  defp reply(_, {:error, :InvalidRequest}), do: {:error, :invalid_request}
  defp reply(_, {:error, _}), do: {:error, :handler}

  defp reply(method, {:ok, {:Send, code, fields, entity}}) when is_list(fields) do
    with true <- length(fields) in 3..4,
         true <- Enum.all?(@defaults, &(&1 in fields)),
         true <- valid_reply?(method, code, fields -- @defaults, entity) do
      {:ok, code, fields, entity}
    else
      _ -> {:error, :invalid_response}
    end
  end

  defp reply(_, _), do: {:error, :invalid_response}

  defp valid_reply?(_, 204, [], :Empty), do: true

  defp valid_reply?("POST", 303, [{:Location, path}], :Empty)
       when is_binary(path) and byte_size(path) <= 256,
       do: Regex.match?(~r/\A\/(?:[a-zA-Z0-9_~-]+(?:\/[a-zA-Z0-9_~-]+)*)?\z/, path)

  defp valid_reply?(method, code, extra, {media, text})
       when (code == 200 or code in @errors) and media in [:Plain, :Html] and is_binary(text) and
              byte_size(text) <= 4096 do
    expected =
      case {code, method} do
        {405, "GET"} -> [:AllowPost]
        {405, "POST"} -> [:AllowGet]
        _ -> []
      end

    String.valid?(text) and extra == expected
  end

  defp valid_reply?(_, _, _, _), do: false
end

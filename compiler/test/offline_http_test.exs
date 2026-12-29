Code.require_file("../ops/hosts/http_fixture.exs", __DIR__)

defmodule Ternlo.OfflineHTTPTest do
  use ExUnit.Case

  @source Ternlo.HTTPFixture.source()
  @request %{
    method: "GET",
    path: "/articles/orchard-notes/",
    query: "q=a%20b",
    headers: [{"accept", "text/plain"}, {"x-example", "two"}],
    body: ""
  }

  defmodule Host do
    def call(artifact, request) do
      with :ok <- Ternlo.HTTPFixture.check(artifact), do: invoke(artifact, request)
    end

    # VM.execute loads the compiled fixture on a fresh OTP VM and rechecks its digest.
    # Pass request data separately from the fixed runner. No grants are opened.
    defp invoke(artifact, req) do
      input = {req.method, req.path, req.query, req.headers, req.body}

      {log, status} =
        Ternlo.VM.execute([artifact], input, """
        {Method,Path,Query,Headers,Body} = Input,
        Request = {'Request',Method,Path,Query,Headers,Body},
        case 'probe.http':handle(Request,ternlo_rt:deadline(2000)) of
            {ok,{'Response',200,<<"text/plain; charset=utf-8">>,Text}}
                when is_binary(Text), byte_size(Text) =< 4096 ->
                io:put_chars(json:encode([200,<<"text/plain; charset=utf-8">>,Text])), halt(0);
            {error,'InvalidRequest'} -> halt(2);
            _ -> halt(3)
        end.
        """)

      case status do
        0 ->
          [code, media, body] = JSON.decode!(log)
          {:ok, code, media, body}

        2 ->
          {:error, :invalid_request}

        3 ->
          {:error, :invalid_response}

        _ ->
          raise "fixture VM failed: #{log}"
      end
    end
  end

  test "fresh handler accepts only the exact request and returns plain text" do
    assert {:ok, artifact} = Ternlo.compile(@source)
    assert {:ok, 200, "text/plain; charset=utf-8", "hello"} = Host.call(artifact, @request)

    for change <- [
          %{method: "POST"},
          %{path: "/articles/orchard-notes"},
          %{query: "q=a b"},
          %{headers: [{"accept", "text/html"}, {"x-example", "two"}]},
          %{body: "unexpected"}
        ] do
      assert {:error, :invalid_request} = Host.call(artifact, Map.merge(@request, change))
    end
  end

  test "the compiler rejects effects in a pure handler and the host rejects an ordinary handler" do
    source =
      String.replace(
        @source,
        "let target =",
        "let timer = Deadline.after_ms(1)\n    let target ="
      )

    assert {:error, [%{code: "E2001"} | _]} = Ternlo.compile(source)
    {:ok, ordinary} = Ternlo.compile(String.replace(source, "pub pure fn", "pub fn"))
    assert [%{pure: false}] = ordinary.manifest.exports
    assert {:error, :contract} = Host.call(ordinary, @request)
  end

  test "rejects incompatible exports and opaque or changed layouts before loading" do
    {:ok, artifact} = Ternlo.compile(@source)
    m = artifact.manifest
    [export] = m.exports
    [request, response] = m.types

    for exports <- [
          [],
          [%{export | name: "other"}],
          [%{export | pure: false}],
          [%{export | optional: ["deadline"]}],
          [%{export | parameters: Enum.reverse(export.parameters)}],
          [%{export | returns: "Result<Response, CallError>"}],
          [Map.put(export, :interfaces, [%{method: "hidden"}])]
        ] do
      assert {:error, :contract} =
               Host.call(%{artifact | manifest: %{m | exports: exports}}, @request)
    end

    fields = List.update_at(request.fields, 3, &%{&1 | type: "List<(String, Int)>"})

    for types <- [
          [%{name: "Request", opaque: true}, response],
          [%{request | fields: fields}, response],
          [request, %{response | fields: Enum.reverse(response.fields)}]
        ] do
      assert {:error, :contract} =
               Host.call(%{artifact | manifest: %{m | types: types}}, @request)
    end

    assert {:error, :contract} =
             Host.call(%{artifact | beam: artifact.beam <> "changed"}, @request)
  end

  test "the real BEAM arity includes hidden interface arguments" do
    {:ok, expected} = Ternlo.compile(@source)

    {:ok, generic} =
      Ternlo.compile("""
      module probe.http
      pub interface Sized {
          pure fn size(self: Self) -> Int
      }
      pub pure fn handle<T: Sized>(req: T, deadline: Deadline) -> Int {
          Sized.size(req)
      }
      """)

    assert [%{parameters: [_, _], interfaces: [_]}] = generic.manifest.exports
    assert {:ok, {:"probe.http", [exports: exports]}} = :beam_lib.chunks(generic.beam, [:exports])
    assert {:handle, 3} in exports
    assert {:error, :contract} = Host.call(generic, @request)

    # Even a matching displayed signature cannot stand in for the exported arity.
    mismatched = %{
      generic.manifest
      | exports: expected.manifest.exports,
        types: expected.manifest.types
    }

    assert {:error, :contract} = Host.call(%{generic | manifest: mismatched}, @request)
  end

  test "a response can be well typed but invalid for the host" do
    for {from, to} <- [{"status: 200", "status: 999"}, {"text/plain; charset=utf-8", "text/html"}] do
      {:ok, artifact} = Ternlo.compile(String.replace(@source, from, to))
      assert {:error, :invalid_response} = Host.call(artifact, @request)
    end
  end
end

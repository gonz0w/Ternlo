# A single, pinned fixture contract. Only accept artifacts from Ternlo.compile/1
# in this test. A digest does not authenticate externally supplied metadata.
defmodule Ternlo.HTTPFixture do
  @source """
  module probe.http

  pub type Request {
      method: String,
      path: String,
      query: String,
      headers: List<(String, String)>,
      body: String,
  }

  pub type Response {
      status: Int,
      media: String,
      body: String,
  }

  pub pure fn handle(req: Request, deadline: Deadline) -> Result<Response, ServiceError> {
      let target = req.path == "/articles/orchard-notes/" && req.query == "q=a%20b"
      let accepts = req.headers == [("accept", "text/plain"), ("x-example", "two")]
      if req.method == "GET" && target && accepts && req.body == "" {
          Ok(Response(status: 200, media: "text/plain; charset=utf-8", body: "hello"))
      } else {
          Err(ServiceError.InvalidRequest)
      }
  }
  """

  def source, do: @source

  @module_name "probe.http"
  @export %{
    name: "handle",
    pure: true,
    parameters: [%{name: "req", type: "Request"}, %{name: "deadline", type: "Deadline"}],
    returns: "Result<Response, ServiceError>",
    optional: [],
    sendable: []
  }
  @types [
    %{
      name: "Request",
      fields: [
        %{name: "method", type: "String"},
        %{name: "path", type: "String"},
        %{name: "query", type: "String"},
        %{name: "headers", type: "List<(String, String)>"},
        %{name: "body", type: "String"}
      ]
    },
    %{
      name: "Response",
      fields: [
        %{name: "status", type: "Int"},
        %{name: "media", type: "String"},
        %{name: "body", type: "String"}
      ]
    }
  ]

  def check(artifact) do
    digest = :crypto.hash(:sha256, artifact.beam) |> Base.encode16(case: :lower)

    with @module_name <- artifact.name,
         %{
           format: 1,
           module: @module_name,
           beam_sha256: ^digest,
           exports: [export],
           types: types
         } <- artifact.manifest,
         true <- export == @export and types == @types,
         {:ok, {:"probe.http", [exports: exports]}} <-
           :beam_lib.chunks(artifact.beam, [:exports]),
         true <- {:handle, 2} in exports do
      :ok
    else
      _ -> {:error, :contract}
    end
  end
end

defmodule Ternlo.FeedbackFixture do
  @moduledoc false
  alias Ternlo.Ecosystem

  def workspace(dir) do
    File.mkdir_p!(Path.join(dir, "src"))

    File.write!(
      Path.join(dir, "ternlo.json"),
      JSON.encode!(%{name: "feedback", version: "0.1.0", dependencies: %{}, capabilities: []})
    )

    types =
      File.read!(Path.join(__DIR__, "browser_v1.ternlo"))
      |> String.split("pub pure fn handle")
      |> hd()

    encoded = "csrf=proof-a&message=Good%20morning" |> :binary.bin_to_list() |> Enum.join(", ")

    source = """
    pub type Decision {
        Respond(BrowserReply),
        SubmitFeedback(String),
    }

    pub pure fn handle(req: BrowserRequest, deadline: Deadline) -> Result<Decision, ServiceError> {
        let defaults = [PrivateNoStore, RestrictiveCsp, NoSniff]
        match req.method {
            Get => if req.path == bytes[47, 104, 116, 109, 108] {
                Ok(Respond(Send(200, defaults, Html("<p>hello</p>"))))
            } else if req.path == bytes[47, 102, 101, 101, 100, 98, 97, 99, 107] {
                Ok(Respond(Send(405, [AllowPost, ..defaults], Plain("method"))))
            } else {
                Ok(Respond(Send(200, defaults, Plain("hello"))))
            },
            Post => if req.path == bytes[47, 97] {
                Ok(Respond(Send(303, [Location("/greeting"), ..defaults], Empty)))
            } else if req.path == bytes[47, 98] {
                Ok(Respond(Send(204, defaults, Empty)))
            } else if req.path == bytes[47, 99] {
                Ok(Respond(Send(200, defaults, Plain("saved"))))
            } else if req.body == bytes[#{encoded}] {
                Ok(SubmitFeedback("changed"))
            } else {
                Ok(SubmitFeedback("Good morning"))
            },
        }
    }
    """

    File.write!(Path.join(dir, "src/app.ternlo"), types <> source)
    plan = Ecosystem.resolve(dir)
    Ecosystem.approve(dir, plan.digest)
    plan.digest
  end
end

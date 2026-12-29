defmodule Ternlo.Token do
  @moduledoc "A physical token. Byte offsets are zero-based and end-exclusive. Lines and scalar columns start at one."
  @enforce_keys [:kind, :text, :start, :stop, :line, :column]
  defstruct @enforce_keys
end

defmodule Ternlo.Diagnostic do
  @moduledoc "A stable diagnostic code and primary source span. Rendering omits source contents."
  @enforce_keys [:code, :message, :start, :stop, :line, :column]
  defstruct @enforce_keys

  def new(location, code, message) do
    struct!(__MODULE__,
      code: code,
      message: message,
      start: location.start,
      stop: location.stop,
      line: location.line,
      column: location.column
    )
  end

  def render(error, path),
    do: "#{path}:#{error.line}:#{error.column} #{error.code} #{error.message}"
end

defmodule Ternlo.Node do
  @moduledoc "Syntax node with an end-exclusive byte range. Fields contain tokens, child nodes and lists."
  @enforce_keys [:kind, :start, :stop, :fields]
  defstruct @enforce_keys
end

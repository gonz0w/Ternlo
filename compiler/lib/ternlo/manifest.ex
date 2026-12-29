defmodule Ternlo.Manifest do
  @moduledoc "Build identity, public type information and source locations. No source text."
  alias Ternlo.Checker.Types

  def build(source, ir, beam) do
    exports =
      for f <- ir.functions, f.public do
        %{
          name: f.name,
          pure: f.pure,
          optional: f.optional,
          sendable: Enum.map(f.bounds, &Types.show/1),
          parameters:
            Enum.map(
              Enum.reject(f.params, &(&1.type == "#method")),
              &%{name: &1.args.name, type: Types.show(&1.type)}
            ),
          returns: Types.show(f.result)
        }
        |> bound_metadata(f.witnesses)
      end

    locations =
      for f <- ir.functions do
        {start, stop} = f.body.span

        %{
          function: f.name,
          arity: length(f.params),
          line: f.line,
          body_start: start,
          body_stop: stop
        }
      end

    %{
      format: 1,
      module: ir.name,
      compiler: to_string(Application.spec(:ternlo, :vsn)),
      otp: System.otp_release(),
      source_sha256: digest(source),
      beam_sha256: digest(beam),
      exports: exports,
      types: ir.public_types,
      tests: for(f <- ir.functions, f.test, do: f.name),
      locations: locations
    }
  end

  defp bound_metadata(info, []), do: info

  defp bound_metadata(info, ws),
    do:
      Map.put(
        info,
        :interfaces,
        Enum.map(ws, fn {{"#constraint", [v | args]}, m} ->
          %{
            parameter: Types.show(v),
            arguments: Enum.map(args, &Types.show/1),
            method: m |> String.replace_prefix("$dispatch$", "") |> String.replace("$", ".")
          }
        end)
      )

  defp digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end

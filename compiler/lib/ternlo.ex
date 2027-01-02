defmodule Ternlo do
  @moduledoc "Single-module Ternlo compiler. Compilation never loads the generated module."
  alias Ternlo.{Layout, BootstrapLexer, Parser}

  @doc "Type-check and lower a module without invoking OTP code generation."
  def lower(source) do
    with {:ok, checked} <- check(source), do: Ternlo.IR.lower(checked, source)
  end

  @doc "Produce a BEAM binary without writing release artifacts or loading user code."
  def compile(source) do
    with {:ok, ir} <- lower(source), do: emit(ir, source)
  end

  def emit(ir, source, cache \\ nil, worker \\ nil) do
    with {:ok, beam} <- Ternlo.Backend.compile(ir, cache, worker) do
      {:ok,
       %{name: ir.name, beam: beam, ir: ir, manifest: Ternlo.Manifest.build(source, ir, beam)}}
    end
  end

  def check(source) do
    with {:ok, tree} <- parse(source), do: Ternlo.Checker.check(tree, source)
  end

  def parse(source) do
    with {:ok, tokens} <- BootstrapLexer.scan(source) do
      tokens |> Layout.logical() |> Parser.parse()
    end
  end
end

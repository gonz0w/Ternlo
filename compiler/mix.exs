defmodule Ternlo.MixProject do
  use Mix.Project

  def application, do: [extra_applications: [:crypto]]

  def project do
    [app: :ternlo, version: "0.1.0-dev", elixir: "~> 1.20", deps: []]
  end
end

defmodule AtomvmZtl.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/kentaro/atomvm_ztl"

  def project do
    [
      app: :atomvm_ztl,
      version: @version,
      elixir: "~> 1.15",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: false,
      deps: deps(),
      aliases: aliases(),
      dialyzer: dialyzer(),
      # The ztl module is NIF stubs, unreachable on the host by design
      test_coverage: [summary: [threshold: 85], ignore_modules: [:ztl]],

      # Hex
      description:
        "AtomVM NIFs for LOLIPOP Zero Trust Link on ESP32 — " <>
          "join a ZTL mesh network from Elixir on a microcontroller",
      package: package(),

      # Docs
      name: "atomvm_ztl",
      source_url: @source_url,
      docs: docs()
    ]
  end

  def cli do
    [preferred_envs: [check: :test]]
  end

  def application do
    [
      extra_applications: []
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false}
    ]
  end

  defp aliases do
    [
      check: [
        "format --check-formatted",
        "compile --warnings-as-errors",
        "test --cover",
        "credo --strict",
        "dialyzer"
      ]
    ]
  end

  defp dialyzer do
    [
      plt_add_apps: [:ex_unit],
      plt_file: {:no_warn, "priv/plts/dialyzer.plt"},
      flags: [:error_handling, :underspecs]
    ]
  end

  defp package do
    [
      files: [
        "lib",
        "src",
        "nifs",
        "CMakeLists.txt",
        "Kconfig",
        "idf_component.yml",
        "mix.exs",
        "README.md",
        "CHANGELOG.md",
        "LICENSE"
      ],
      licenses: ["Apache-2.0"],
      links: %{
        "GitHub" => @source_url,
        "AtomVM" => "https://www.atomvm.net/",
        "LOLIPOP ZTL" => "https://ztna.lolipop.jp/"
      }
    ]
  end

  defp docs do
    [
      main: "readme",
      extras: ["README.md", "CHANGELOG.md"],
      source_ref: "v#{@version}"
    ]
  end
end

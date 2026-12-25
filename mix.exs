defmodule Matara.MixProject do
  use Mix.Project

  def project do
    [
      app: :matara,
      version: "0.3.0",
      source_url: "https://github.com/arig-si/matara",
      package: [licenses: ["Apache-2.0"]],
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader],
      test_coverage: [
        summary: [threshold: 91],
        ignore_modules: [
          ~r/^Mix\.Tasks\./,
          ~r/^ExOpenApiUtils\.Mapper\.Matara\./,
          ~r/^Jason\.Encoder\.Matara\.OpenApiSchema\./,
          ~r/^Matara\.OpenApiSchema\./,
          ~r/^Inspect\.Matara\./,
          ~r/^MataraOps\./,
          ~r/^MataraWeb\.Volt\./,
          ~r/^ExOpenApiUtils\.Mapper\./,
          ~r/^Matara\.OpenApiSchema\./,
          Matara.Files.Storage.S3
        ]
      ]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Matara.Application, []},
      extra_applications: [:logger, :runtime_tools, :xmerl]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test, "matara.arch.check": :dev]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:hammer, "~> 7.0"},
      {:bcrypt_elixir, "~> 4.0"},
      {:bodyguard, "~> 2.4"},
      {:exile, "~> 0.15"},
      {:mdex, "~> 0.15"},
      {:phoenix, "~> 1.8"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:oban, "~> 2.24"},
      {:open_api_spex, "~> 3.22"},
      {:ex_open_api_utils, "~> 0.18"},
      {:anubis_mcp, "~> 2.2"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:phoenix_live_dashboard, "~> 0.9"},
      {:volt,
       git: "https://github.com/neerfri/volt.git", ref: "90da9d4a9f73345ffd60121b54a5b90a4fb7427f"},
      {:live_svelte, "~> 0.18.0"},
      {:quickbeam, "~> 0.11.3"},
      {:swoosh, "~> 1.16"},
      {:req, "~> 0.5"},
      {:jsv, "~> 0.29"},
      {:mint, "~> 1.11"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:reach, "~> 2.8", only: [:dev, :test], runtime: false},
      {:ex_ast, "~> 0.16.0", only: [:dev, :test], runtime: false, override: true},
      {:usage_rules, "~> 1.3", only: :dev, runtime: false},
      {:styler, "~> 1.12", only: [:dev, :test], runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_dna, "~> 1.6", only: [:dev, :test], runtime: false},
      {:yaml, "~> 0.5", only: [:dev, :test], runtime: false},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:typeid_elixir, "~> 1.1"},
      {:dns_cluster, "~> 0.3"},
      {:bandit, "~> 1.5"},
      {:websock_adapter, "~> 0.5"},
      {:mint_web_socket, "~> 1.0"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": ["matara.assets.install_npm"],
      "assets.build": ["compile", "matara.volt.build"],
      "assets.deploy": [
        "matara.assets.install_npm",
        "matara.volt.build",
        "phx.digest"
      ],
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format",
        "test --warnings-as-errors"
      ]
    ]
  end
end

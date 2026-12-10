[
  line_length: 98,
  import_deps: [:ecto, :ecto_sql, :phoenix],
  subdirectories: ["priv/*/migrations"],
  plugins: [Styler, Phoenix.LiveView.HTMLFormatter],
  inputs: ["*.{heex,ex,exs}", "{config,dev,lib,test}/**/*.{heex,ex,exs}", "priv/*/seeds.exs"]
]

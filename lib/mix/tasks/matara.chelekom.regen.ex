defmodule Mix.Tasks.Matara.Chelekom.Regen do
  @shortdoc "Regenerates the prefixed Chelekom components"

  @moduledoc """
  Regenerates every `mishka_` prefixed Chelekom component into
  `lib/matara_web/components/mishka/` from the locked Chelekom version. How they are
  generated is in `priv/mishka_chelekom/config.exs`. The generated files MUST NOT be edited.

      HEX_OFFLINE=1 MIX_ENV=dev mix matara.chelekom.regen
      HEX_OFFLINE=1 MIX_ENV=dev mix matara.chelekom.regen --check

  With `--check` nothing is kept: the task fails when a generated file, or one of the shared
  CSS files the generator fills, differs from what the generator produces. The generator also
  rewrites `assets/js/app.js` and `assets/vendor/collapsible.js`; those hold our own changes,
  so the task puts them back as they were.
  """

  use Mix.Task

  @components ~w(accordion alert badge blockquote button card chat collapse divider drawer
                 dropdown email_field icon layout list modal native_select navbar password_field
                 progress stat table text_field textarea_field timeline typography)

  @target "lib/matara_web/components/mishka"
  @staging "lib/matara_web/components"
  @shared_css ~w(assets/css/app.css assets/vendor/mishka_chelekom.css)
  @untouched ~w(assets/js/app.js assets/vendor/collapsible.js)

  @impl Mix.Task
  def run(args) do
    untouched = snapshot(@untouched)
    before = snapshot(watched())

    Mix.Task.run("mishka.ui.gen.components", [Enum.join(@components, ","), "--yes"])

    File.rm_rf!(@target)
    File.mkdir_p!(@target)

    for file <- Path.wildcard("#{@staging}/mishka_*.ex") do
      File.rename!(file, Path.join(@target, Path.basename(file)))
    end

    restore(untouched)

    if "--check" in args do
      generated = snapshot(watched())
      File.rm_rf!(@target)
      restore(before)

      case for(
             path <- Map.keys(Map.merge(before, generated)),
             before[path] != generated[path],
             do: path
           ) do
        [] ->
          :ok

        paths ->
          Mix.raise(
            "Regenerating the Chelekom components changed:\n" <> Enum.join(Enum.sort(paths), "\n")
          )
      end
    end
  end

  defp watched, do: @shared_css ++ Path.wildcard("#{@target}/*.ex")

  defp snapshot(paths), do: Map.new(paths, &{&1, File.read!(&1)})

  defp restore(snapshot) do
    for {path, content} <- snapshot do
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, content)
    end
  end
end

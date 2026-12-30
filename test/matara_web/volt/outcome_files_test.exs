defmodule MataraWeb.Volt.OutcomeFilesTest do
  use ExUnit.Case, async: false

  alias MataraWeb.Volt.Build.ServerResolve
  alias MataraWeb.Volt.Build.SvelteModules

  @moduletag timeout: 600_000

  setup_all do
    outdir = Path.join(Mix.Project.build_path(), "outcome_files_test")
    on_exit(fn -> File.rm_rf!(outdir) end)
    config = Volt.Config.build()

    {:ok, _} =
      Volt.Builder.build(
        entry: "test/support/js/outcome_files.js",
        outdir: outdir,
        name: "outcome_files",
        format: :iife,
        hash: false,
        minify: false,
        sourcemap: false,
        code_splitting: false,
        target: to_string(config.target),
        aliases: config.aliases,
        resolve_dirs: config.resolve_dirs,
        mode: "production",
        plugins: [
          ServerResolve,
          {Volt.Plugin.Svelte, generate: :server},
          {SvelteModules, generate: :server}
        ]
      )

    %{bundle: File.read!(Path.join(outdir, "outcome_files.js"))}
  end

  @legacy [
    %{"label" => "Request link", "href" => "/request"},
    %{"label" => "Legacy bundle", "href" => "/bundle.zip"}
  ]

  test "Attachments is absent when empty and unchanged for existing links and bundles", %{
    bundle: bundle
  } do
    assert attachment_headings(render(bundle, [], [])) == []

    doc = render(bundle, [], @legacy)
    assert attachment_headings(doc) == ["Attachments"]
    assert_attachment_rows(doc, ["/request", "/bundle.zip"])
  end

  test "one Attachments list shows returned Files first with escaped labels, Download and optional Preview",
       %{bundle: bundle} do
    label = ~s(<b data-return-label="literal">report</b>.md)

    report = %{
      "label" => label,
      "downloadUrl" => "/delivery/report",
      "preview" => %{"kind" => "markdown", "url" => "/preview/report"}
    }

    data = %{"label" => "data.bin", "downloadUrl" => "/delivery/data", "preview" => nil}

    for legacy <- [@legacy, []] do
      doc = render(bundle, [report, data], legacy)
      assert attachment_headings(doc) == ["Attachments"]

      assert_attachment_rows(
        doc,
        ["/delivery/report", "/delivery/data"] ++ Enum.map(legacy, & &1["href"])
      )

      text = Floki.text(doc, sep: " ")
      assert text =~ label
      assert text =~ "data.bin"
      assert Floki.find(doc, "[data-return-label]") == []
      assert length(Regex.scan(~r/\bPreview\b/, text)) == 1
    end
  end

  defp attachment_headings(doc) do
    for heading <- Floki.find(doc, "h1,h2,h3,h4,h5,h6"),
        text = Floki.text(heading),
        text in ["Attachments", "Files"],
        do: text
  end

  defp assert_attachment_rows(doc, hrefs) do
    lists =
      for list <- Floki.find(doc, "ul"),
          Enum.any?(Floki.attribute([list], "a", "href"), &(&1 in hrefs)),
          do: list

    assert [list] = lists

    assert Enum.map(Floki.find([list], "ul > li"), &Floki.attribute([&1], "a", "href")) ==
             Enum.map(hrefs, &[&1])

    for href <- hrefs do
      assert Enum.count(Floki.attribute(doc, "a", "href"), &(&1 == href)) == 1
    end
  end

  defp render(bundle, files, attachments) do
    {:ok, js} = QuickBEAM.start()
    {:ok, _} = QuickBEAM.eval(js, bundle)
    {:ok, html} = QuickBEAM.call(js, "renderOutcome", [files, attachments])
    Floki.parse_fragment!(html)
  end
end

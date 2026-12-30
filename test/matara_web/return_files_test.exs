defmodule MataraWeb.ReturnFiles.PreviewTest do
  use ExUnit.Case, async: true

  alias MataraWeb.Markdown

  test "preview markdown cannot load external content or link to executable URLs" do
    markdown = """
    ![remote](https://example.test/tracker.png)

    <iframe src="https://example.test/embedded"></iframe>

    [Encoded scheme](j&#x61;vascript:alert%281%29)

    [Docs](https://example.test/docs)
    """

    html = Markdown.to_preview_html(markdown)
    refute html =~ "<img"
    refute html =~ "<iframe"
    refute html =~ ~s(href="javascript:)
    assert html =~ ~s(href="https://example.test/docs")
  end
end

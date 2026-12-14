defmodule MataraWeb.MarkdownTest do
  use ExUnit.Case, async: true

  alias MataraWeb.Markdown

  test "drops scripts, demotes headings and opens links in a new tab" do
    html = Markdown.to_html("# Title\n\n<script>alert(1)</script>\n\n[docs](https://example.com)")

    assert html =~ "<h3>Title</h3>"
    refute html =~ "<script>"
    assert html =~ ~s(<a target="_blank" href="https://example.com")
  end

  test "escapes text the parser cannot read" do
    assert Markdown.to_html("<b>bold</b>" <> <<255>>) == "&lt;b&gt;bold&lt;/b&gt;" <> <<255>>
  end
end

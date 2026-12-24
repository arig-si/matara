defmodule Matara.Extensions.UiFragmentTest do
  use ExUnit.Case, async: true

  alias Matara.Extensions.UiFragment

  @identifier "com.example.github"

  defp parse(fragment), do: UiFragment.parse(fragment, @identifier)

  test "reads a fragment" do
    fragment = """
    <stack>
      <badge tone="success">Connected</badge>
      <facts>
        <fact label="GitHub App">matara2</fact>
        <fact label="Installed on">arig-si</fact>
      </facts>
      <button-link href="/connect">Connect another account</button-link>
    </stack>
    """

    assert parse(fragment) ==
             {:ok,
              {"stack", %{},
               [
                 {"badge", %{"tone" => "success"}, ["Connected"]},
                 {"facts", %{},
                  [
                    {"fact", %{"label" => "GitHub App"}, ["matara2"]},
                    {"fact", %{"label" => "Installed on"}, ["arig-si"]}
                  ]},
                 {"button-link", %{"href" => "/ext/com.example.github/connect"},
                  ["Connect another account"]}
               ]}}
  end

  test "keeps text as text" do
    assert parse(~s(<text tone="muted">a &lt;b&gt; &amp; <![CDATA[<i>]]><!-- c --> d</text>)) ==
             {:ok, {"text", %{"tone" => "muted"}, ["a <b> & <i> d"]}}
  end

  test "reads an XML declaration and 8 levels" do
    fragment = ~s(<?xml version="1.0"?>) <> nested(8)

    assert {:ok, {"stack", %{}, [_]}} = parse(fragment)
  end

  defp nested(depth),
    do: String.duplicate("<stack>", depth) <> String.duplicate("</stack>", depth)

  test "refuses what is not well-formed" do
    for fragment <- [
          "",
          "<stack>",
          "<stack></text>",
          "<stack/><stack/>",
          "<stack/>junk",
          "Connected",
          "<text>&nope;</text>",
          ~s(<text tone="muted" tone="muted"/>)
        ] do
      assert parse(fragment) == {:error, :not_well_formed}, fragment
    end
  end

  test "refuses more than 64 KiB" do
    padding = String.duplicate("a", 65_536 - byte_size("<text></text>"))

    assert {:ok, _} = parse("<text>#{padding}</text>")
    assert parse("<text>#{padding}a</text>") == {:error, :too_large}
  end

  test "refuses more than 8 levels" do
    assert parse(nested(9)) == {:error, :too_deep}
  end

  test "refuses what is not UTF-8" do
    assert parse(<<"<text>", 0xFF, "</text>">>) == {:error, :not_utf8}
    assert parse(<<0xFE, 0xFF, 0, ?<, 0, ?a, 0, ?/, 0, ?>>>) == {:error, :not_utf8}
  end

  test "refuses a declaration of another encoding" do
    for encoding <- ["ISO-8859-1", "us-ascii", "UTF-16"] do
      for start <- ["", "\uFEFF"] do
        fragment = start <> ~s(<?xml version="1.0" encoding="#{encoding}"?><text>é</text>)

        assert parse(fragment) == {:error, :not_utf8}, fragment
      end
    end

    assert parse(~s(<?xml version="1.0" encoding='utf-8'?><text>é</text>)) ==
             {:ok, {"text", %{}, ["é"]}}
  end

  test "refuses an identifier that is not an Extension identifier" do
    for identifier <- ["../../users", "com.example.a/..", "", nil] do
      assert UiFragment.parse(~s(<button-link href="/c">a</button-link>), identifier) ==
               {:error, :invalid_identifier}
    end
  end

  test "refuses a DOCTYPE and an entity declaration" do
    for fragment <- [
          "<!DOCTYPE stack><stack/>",
          ~s(<!DOCTYPE text [<!ENTITY a "b">]><text>&a;</text>),
          ~s(<!DOCTYPE stack SYSTEM "file:///etc/passwd"><stack/>),
          ~s(<text><!ENTITY a "b"></text>)
        ] do
      assert parse(fragment) == {:error, :doctype}, fragment
    end
  end

  test "refuses a processing instruction" do
    for fragment <- ["<?run me?><stack/>", "<stack><?run me?></stack>"] do
      assert parse(fragment) == {:error, :processing_instruction}, fragment
    end

    assert {:error, _} = parse("<stack/><?run me?>")
  end

  test "refuses another tag, also a namespaced one" do
    assert parse("<stack><script/></stack>") == {:error, :unknown_tag}
    assert parse("<x:stack/>") == {:error, :unknown_tag}
  end

  test "refuses a tag where it does not belong" do
    for fragment <- [
          ~s(<fact label="a">b</fact>),
          ~s(<stack><fact label="a">b</fact></stack>),
          "<facts><badge>a</badge></facts>",
          "<text><badge>a</badge></text>"
        ] do
      assert parse(fragment) == {:error, :unexpected_tag}, fragment
    end
  end

  test "refuses text outside the tags that hold it" do
    assert parse("<stack>loose</stack>") == {:error, :unexpected_text}
    assert parse("<facts>loose</facts>") == {:error, :unexpected_text}
  end

  test "refuses another attribute" do
    for fragment <- [
          ~s(<stack class="a"/>),
          ~s(<text onclick="a">b</text>),
          ~s(<text xml:lang="en">b</text>),
          ~s(<stack xmlns="urn:a"/>),
          ~s(<stack xmlns:a="urn:a"/>)
        ] do
      assert parse(fragment) == {:error, :unknown_attribute}, fragment
    end
  end

  test "refuses a wrong value" do
    assert parse(~s(<text tone="danger">a</text>)) == {:error, :invalid_value}
    assert parse(~s(<badge tone="muted">a</badge>)) == {:error, :invalid_value}
  end

  test "refuses a tag without a required attribute" do
    assert parse("<facts><fact>a</fact></facts>") == {:error, :missing_attribute}
    assert parse("<button-link>a</button-link>") == {:error, :missing_attribute}
  end

  test "puts an href under the Extension" do
    assert parse(~s(<button-link href="/a/b?c=../d#e">f</button-link>)) ==
             {:ok, {"button-link", %{"href" => "/ext/com.example.github/a/b?c=../d#e"}, ["f"]}}
  end

  test "refuses an href that is not a path under the Extension" do
    for href <- [
          "",
          "connect",
          "https://evil.example/",
          "javascript:alert(1)",
          "//evil.example/",
          "/../users/settings",
          "/a/../../b",
          "/%2e%2e/users",
          "/.%2E/users",
          "/a%2f..%2fb",
          "/a%5c..%5cb",
          "/a\\..\\b",
          "/a b",
          "/&#9;/evil",
          "/%zz"
        ] do
      assert parse(~s(<button-link href="#{href}">a</button-link>)) == {:error, :invalid_href},
             href
    end
  end

  test "makes no atoms from the fragment" do
    parse("<stack/>")
    before = :erlang.system_info(:atom_count)

    for n <- 1..200 do
      parse(~s(<tag#{n}x attribute#{n}x="1" xmlns:ns#{n}x="urn:#{n}x"/>))
    end

    assert :erlang.system_info(:atom_count) - before < 100
  end
end

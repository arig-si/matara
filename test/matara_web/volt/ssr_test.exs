defmodule MataraWeb.Volt.SSRTest do
  use ExUnit.Case, async: false

  alias MataraWeb.Volt.SSR

  @echo_bundle """
  globalThis.render = (name, props, slots) => ({props: JSON.stringify(props), slots: JSON.stringify(slots)})
  """

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    bundle_path = Path.join(tmp_dir, "server.js")
    File.write!(bundle_path, @echo_bundle)

    :ok = Supervisor.terminate_child(Matara.Supervisor, SSR)
    on_exit(fn -> {:ok, _} = Supervisor.restart_child(Matara.Supervisor, SSR) end)
    start_supervised!({SSR, bundle_path: bundle_path})

    :ok
  end

  test "a component receives on the server what it receives in the browser" do
    props = %{
      email: nil,
      nested: %{user: %{name: nil, admin?: false}, empty: %{}},
      list: [nil, true, [nil], %{note: nil}],
      tuple: {:open, nil},
      atoms: [:open, :undefined, :null],
      uri: URI.parse("/orders"),
      at: ~U[2026-01-31 20:31:10Z]
    }

    result = SSR.render("Echo", props, %{default: nil})

    assert JSON.decode!(result["props"]) == JSON.decode!(LiveSvelte.JSON.encode!(props))
    assert JSON.decode!(result["slots"]) == %{"default" => nil}

    assert %{"email" => nil, "list" => [nil, true, [nil], %{"note" => nil}]} =
             JSON.decode!(result["props"])
  end
end

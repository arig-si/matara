defmodule Matara.Extensions.HubTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureLog

  alias JSONRPC.Error
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias Matara.Extensions.Hub
  alias MataraWeb.ScriptedExtension

  @identifier "com.example.clone"
  @unavailable "Extension #{@identifier} is unavailable"
  @timings [first_retry: 20, max_retry: 40, ping: 20, silence: 2_000, initialize: 500]

  setup do
    hub = :"extensions_#{System.unique_integer([:positive])}"
    Extensions.subscribe_to_faults(hub)
    start_supervised!({Hub, name: hub, callers: [self()], timings: @timings})
    assert_receive {:extension_faults, []}

    %{
      hub: hub,
      url: ScriptedExtension.start!(),
      owner: Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    }
  end

  defp register(ctx, identifier \\ @identifier) do
    {:ok, %{key: key}} =
      Extensions.register(ctx.owner, identifier, %{"websocket_url" => ctx.url})

    key
  end

  defp connect(identifier \\ @identifier) do
    assert_receive {:from_matara, socket,
                    %{
                      "method" => "initialize",
                      "params" => %{"extension" => %{"identifier" => ^identifier}}
                    } = request},
                   2_000

    {socket, request}
  end

  defp assert_faults(expected), do: assert_receive({:extension_faults, ^expected}, 2_000)

  test "dials with the key, initializes and is healthy", ctx do
    assert Extensions.healthy?(ctx.hub)
    key = register(ctx)

    assert_receive {:extension_upgrade, "/matara", ["Bearer " <> ^key]}, 2_000
    {socket, request} = connect()

    assert %{"jsonrpc" => "2.0", "params" => %{"protocolVersion" => 1}} = request
    assert_faults([@unavailable])
    refute Extensions.healthy?(ctx.hub)

    ScriptedExtension.answer_initialize(socket, request, %{
      "hooks" => ["workbench/prepare"],
      "events" => ["workbench/destroyed"]
    })

    assert_faults([])
    assert Extensions.healthy?(ctx.hub)

    assert Extensions.connected(ctx.hub) == [
             %{
               identifier: @identifier,
               hooks: ["workbench/prepare"],
               events: ["workbench/destroyed"],
               depends_on: []
             }
           ]
  end

  test "sends a request and gives its result or error", ctx do
    register(ctx)
    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request)
    assert_faults([@unavailable])
    assert_faults([])

    task =
      Task.async(fn -> Extensions.request(@identifier, "x/y", %{a: 1}, 2_000, ctx.hub) end)

    assert_receive {:from_matara, ^socket,
                    %{"method" => "x/y", "id" => id, "params" => %{"a" => 1}}}

    ScriptedExtension.push(socket, %{"jsonrpc" => "2.0", "id" => id, "result" => %{"b" => 2}})
    assert Task.await(task) == {:ok, %{"b" => 2}}

    task = Task.async(fn -> Extensions.request(@identifier, "x/y", %{}, 2_000, ctx.hub) end)
    assert_receive {:from_matara, ^socket, %{"method" => "x/y", "id" => id}}

    ScriptedExtension.push(socket, %{
      "jsonrpc" => "2.0",
      "id" => id,
      "error" => %{"code" => -1, "message" => "no"}
    })

    assert {:error, %Error{code: -1, message: "no"}} = Task.await(task)
    assert Extensions.request(@identifier, "x/y", %{}, 20, ctx.hub) == {:error, :timeout}

    assert Extensions.request("com.example.none", "x/y", %{}, 20, ctx.hub) ==
             {:error, :not_connected}

    ScriptedExtension.push(socket, %{"jsonrpc" => "2.0", "id" => 9, "method" => "x/z"})
    assert_receive {:from_matara, ^socket, %{"id" => 9, "error" => %{"code" => -32_601}}}
  end

  test "connects again after a lost connection", ctx do
    register(ctx)
    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request)
    assert_faults([@unavailable])
    assert_faults([])

    log =
      capture_log(fn ->
        ScriptedExtension.disconnect(socket)
        assert_faults([@unavailable])
      end)

    assert log =~ @unavailable

    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request)
    assert_faults([])
  end

  test "names the unknown names an Extension asks for", ctx do
    register(ctx)
    {socket, request} = connect()

    capture_log(fn ->
      ScriptedExtension.answer_initialize(socket, request, %{
        "hooks" => ["workbench/polish"],
        "events" => ["workbench/painted"],
        "dependsOn" => ["si.arig.matara.gitlab"]
      })

      assert_faults([@unavailable])

      assert_faults([
        "Extension #{@identifier} asks for an unknown Extension Hook: workbench/polish",
        "Extension #{@identifier} asks for an unknown Extension Event: workbench/painted",
        "Extension #{@identifier} depends on si.arig.matara.gitlab, which is not registered"
      ])
    end)
  end

  test "closes the connection of a replaced or deleted registration", ctx do
    register(ctx)
    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request)

    key = register(ctx)
    assert_receive {:extension_closed, ^socket}, 2_000
    assert_receive {:extension_upgrade, _path, ["Bearer " <> ^key]}, 2_000
    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request)

    extension = Extensions.get_extension!(ctx.owner, @identifier)
    {:ok, _} = Extensions.delete_extension(ctx.owner, extension)
    assert_receive {:extension_closed, ^socket}, 2_000
    assert Extensions.connected(ctx.hub) == []
  end

  test "an Extension that cannot be reached is unavailable", ctx do
    log =
      capture_log(fn ->
        register(%{ctx | url: "ws://127.0.0.1:1"})
        assert_faults([@unavailable])
        Process.sleep(100)
      end)

    assert length(String.split(log, @unavailable)) == 2
  end
end

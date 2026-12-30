defmodule MataraWeb.WorkItemMcp.Tools.ExtensionToolsTest do
  use MataraWeb.WorkItemMcpCase, async: false

  import ExUnit.CaptureLog

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Execution.Workbenches
  alias Matara.Extensions
  alias Matara.Ids
  alias MataraWeb.ScriptedExtension
  alias MataraWeb.WorkItemMcp.InProcess

  @schema %{
    "type" => "object",
    "properties" => %{"query" => %{"type" => "string"}},
    "required" => ["query"]
  }
  @x_search %{
    "name" => "x_search",
    "description" => "Search posts on X.",
    "inputSchema" => @schema
  }

  setup do
    Extensions.subscribe_to_faults()
    start_supervised!({MataraWeb.ExtensionAPI.Endpoint, callers: [self()]})
    assert_receive {:extension_faults, []}, 2_000

    ctx = supplier_fixture()
    workbench_id = Ids.new_workbench_id()

    {:ok, _workbench} =
      Workbenches.insert(
        id: workbench_id,
        work_item_id: ctx.item_id,
        provider_id: Ids.new_workbench_provider_id(),
        offer: "general",
        state: :ready
      )

    Map.put(ctx, :workbench_id, to_string(workbench_id))
  end

  defp connect_extension(identifier, title, announcement \\ %{"tools" => true}) do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    attrs = %{"title" => title, "websocket_url" => ScriptedExtension.start!()}
    {:ok, _extension} = Extensions.register(owner, identifier, attrs)

    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    assert_receive {:extension_faults, [_unavailable]}, 2_000
    ScriptedExtension.answer_initialize(socket, request, announcement)
    assert_receive {:extension_faults, []}, 2_000
    socket
  end

  defp answer(socket, method, answer) do
    assert_receive {:from_matara, ^socket,
                    %{"method" => ^method, "id" => id, "params" => params}},
                   2_000

    ScriptedExtension.push(socket, Map.merge(%{"jsonrpc" => "2.0", "id" => id}, answer))
    params
  end

  defp list(socket, tools), do: answer(socket, "tool/list", %{"result" => %{"tools" => tools}})

  defp error(message), do: %{"error" => %{"code" => -32_603, "message" => message}}

  defp request(ctx, method, params),
    do: InProcess.handle_request(ctx.supplier, %{"method" => method, "params" => params})

  defp start_listing(ctx) do
    Task.async(fn ->
      {:ok, %{"tools" => tools}} = request(ctx, "tools/list", %{})
      Enum.filter(tools, &(&1["name"] =~ "__"))
    end)
  end

  defp start_call(ctx, name, arguments),
    do:
      Task.async(fn ->
        request(ctx, "tools/call", %{"name" => name, "arguments" => arguments})
      end)

  test "are offered under the Extension's handle, as the Extension describes them", ctx do
    socket = connect_extension("com.example.grok", "Grok")
    listing = start_listing(ctx)
    assert list(socket, [@x_search]) == %{}

    assert [
             %{
               "name" => "grok__x_search",
               "description" => "Search posts on X.",
               "inputSchema" => @schema
             }
           ] = Task.await(listing)
  end

  test "are offered only while the Extension lists them", ctx do
    socket = connect_extension("com.example.grok", "Grok")

    listing = start_listing(ctx)
    list(socket, [])
    assert Task.await(listing) == []

    call = start_call(ctx, "grok__x_search", %{"query" => "ducks"})
    list(socket, [])
    assert {:error, _code, "Tool not found: grok__x_search"} = Task.await(call)
    refute_received {:from_matara, _socket, %{"method" => "tool/call"}}
  end

  test "an Extension without tools is not asked for any", ctx do
    connect_extension("com.example.plain", "Plain", %{})
    assert Task.await(start_listing(ctx)) == []
    refute_received {:from_matara, _socket, %{"method" => "tool/list"}}
  end

  test "an Extension that cannot list its tools hides none of the others'", ctx do
    broken = connect_extension("com.example.broken", "Broken")
    working = connect_extension("com.example.grok", "Grok")

    log =
      capture_log(fn ->
        listing = start_listing(ctx)
        answer(broken, "tool/list", error("Out of order."))

        list(working, [
          @x_search,
          %{"name" => "no description"},
          Map.put(@x_search, "name", "x.y")
        ])

        assert [%{"name" => "grok__x_search"}] = Task.await(listing)
      end)

    assert log =~ "com.example.broken: Out of order."
  end

  test "a call of one of Matara's tools asks no Extension for its tools", ctx do
    connect_extension("com.example.grok", "Grok")

    assert {:ok, %{"structuredContent" => _item}} =
             request(ctx, "tools/call", %{"name" => "work_item", "arguments" => %{}})

    refute_received {:from_matara, _socket, %{"method" => "tool/list"}}
  end

  test "a call sends the Extension the bare name and gives its result as it is", ctx do
    socket = connect_extension("com.example.grok", "Grok")

    for {result, seen} <- [
          {%{"posts" => [%{"text" => "Quack."}]},
           &(&1["structuredContent"] == %{"posts" => [%{"text" => "Quack."}]})},
          {"Quack.", &match?(%{"content" => [%{"text" => "Quack."}]}, &1)},
          {[1, 2], &match?(%{"content" => [%{"text" => "[1,2]"}]}, &1)}
        ] do
      call = start_call(ctx, "grok__x_search", %{"query" => "ducks", "extra" => 1})
      list(socket, [@x_search])

      assert answer(socket, "tool/call", %{"result" => %{"result" => result}}) == %{
               "workbenchId" => ctx.workbench_id,
               "name" => "x_search",
               "arguments" => %{"query" => "ducks", "extra" => 1}
             }

      assert {:ok, %{"isError" => false} = response} = Task.await(call)
      assert seen.(response)
    end
  end

  test "a call gives the Extension's error word for word", ctx do
    socket = connect_extension("com.example.grok", "Grok")
    call = start_call(ctx, "grok__x_search", %{})
    list(socket, [@x_search])
    answer(socket, "tool/call", error("Say what to search for."))

    assert {:ok,
            %{"isError" => true, "structuredContent" => %{"message" => "Say what to search for."}}} =
             Task.await(call)
  end
end

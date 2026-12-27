defmodule MataraWeb.WorkItemMcp.Tools.WebToolsTest do
  use MataraWeb.WorkItemMcpCase, async: false

  import ExUnit.CaptureLog

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Execution.Workbenches
  alias Matara.Extensions
  alias Matara.Ids
  alias MataraWeb.ScriptedExtension
  alias MataraWeb.WorkItemMcp.InProcess
  alias MataraWeb.WorkItemMcp.Tools.WebFetch
  alias MataraWeb.WorkItemMcp.Tools.WebSearch

  @result %{"title" => "Ducks", "url" => "https://ducks.example", "snippet" => "Quack."}
  @url "https://ducks.example"

  setup do
    Extensions.subscribe_to_faults()
    start_supervised!({Extensions.Supervisor, callers: [self()]})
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

  defp connect_extension(identifier) do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    attrs = %{"title" => "Web", "websocket_url" => ScriptedExtension.start!()}
    {:ok, _extension} = Extensions.register(owner, identifier, attrs)

    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    assert_receive {:extension_faults, [_unavailable]}, 2_000
    ScriptedExtension.answer_initialize(socket, request, %{"webProviders" => true})
    assert_receive {:extension_faults, []}, 2_000
    socket
  end

  defp provider(name, can),
    do: %{"name" => name, "search" => :search in can, "fetch" => :fetch in can}

  defp answer(socket, method, answer) do
    assert_receive {:from_matara, ^socket,
                    %{"method" => ^method, "id" => id, "params" => params}},
                   2_000

    ScriptedExtension.push(socket, Map.merge(%{"jsonrpc" => "2.0", "id" => id}, answer))
    params
  end

  defp list(socket, providers),
    do: answer(socket, "webProvider/list", %{"result" => %{"providers" => providers}})

  defp error(message), do: %{"error" => %{"code" => -32_603, "message" => message}}

  defp start_call(ctx, tool, args), do: Task.async(fn -> call_tool(tool, ctx.supplier, args) end)

  defp start_listing(ctx) do
    Task.async(fn ->
      {:ok, %{"tools" => tools}} =
        InProcess.handle_request(ctx.supplier, %{"method" => "tools/list", "params" => %{}})

      for %{"name" => "web_" <> _ = name, "description" => description} <- tools,
          into: %{},
          do: {name, description}
    end)
  end

  test "are offered when a provider can serve them, and name it", ctx do
    assert Task.await(start_listing(ctx)) == %{}

    socket = connect_extension("com.example.web")

    listing = start_listing(ctx)
    list(socket, [])
    assert Task.await(listing) == %{}

    listing = start_listing(ctx)
    list(socket, [provider("perplexity", [:search]), provider("grok", [:search])])
    assert %{"web_search" => description} = offered = Task.await(listing)
    assert description =~ "Providers available now: grok, perplexity."
    refute is_map_key(offered, "web_fetch")

    listing = start_listing(ctx)
    list(socket, [provider("reader", [:fetch])])
    assert %{"web_fetch" => description} = offered = Task.await(listing)
    assert description =~ "Providers available now: reader."
    refute is_map_key(offered, "web_search")
  end

  test "an Extension that cannot list its providers takes no tool from the others", ctx do
    broken = connect_extension("com.example.broken")
    working = connect_extension("com.example.working")

    log =
      capture_log(fn ->
        listing = start_listing(ctx)
        answer(broken, "webProvider/list", error("Out of order."))
        list(working, [provider("grok", [:search])])
        assert %{"web_search" => _description} = Task.await(listing)
      end)

    assert log =~ "com.example.broken: Out of order."
  end

  test "another tool's call asks no Extension for its providers", ctx do
    connect_extension("com.example.web")
    call = %{"name" => "work_item", "arguments" => %{}}

    assert {:ok, %{"structuredContent" => _item}} =
             InProcess.handle_request(ctx.supplier, %{"method" => "tools/call", "params" => call})

    refute_received {:from_matara, _socket, %{"method" => "webProvider/list"}}
  end

  test "search asks the first provider by name and says who answered", ctx do
    socket = connect_extension("com.example.web")
    call = start_call(ctx, WebSearch, %{"query" => "ducks"})
    list(socket, [provider("perplexity", [:search]), provider("grok", [:search])])

    found = %{"results" => [@result], "answer" => "They quack."}

    assert answer(socket, "web/search", %{"result" => found}) ==
             %{"query" => "ducks", "limit" => 5, "provider" => "grok"}

    assert Task.await(call) ==
             {:ok, %{"results" => [@result], "answer" => "They quack.", "provider" => "grok"}}
  end

  test "search goes on to the next provider and lists the failure", ctx do
    socket = connect_extension("com.example.web")
    call = start_call(ctx, WebSearch, %{"query" => "ducks", "limit" => 2})
    list(socket, [provider("grok", [:search]), provider("perplexity", [:search])])

    assert %{"provider" => "grok"} = answer(socket, "web/search", error("Out of credit."))

    assert answer(socket, "web/search", %{"result" => %{"results" => [@result]}}) ==
             %{"query" => "ducks", "limit" => 2, "provider" => "perplexity"}

    assert Task.await(call) ==
             {:ok,
              %{
                "results" => [@result],
                "provider" => "perplexity",
                "errors" => ["Out of credit."]
              }}
  end

  test "search gives every reason when all providers fail", ctx do
    socket = connect_extension("com.example.web")
    call = start_call(ctx, WebSearch, %{"query" => "ducks"})
    list(socket, [provider("grok", [:search]), provider("perplexity", [:search])])
    answer(socket, "web/search", error("Out of credit."))
    answer(socket, "web/search", error("Too busy."))

    assert {:error, %{"message" => "Out of credit.\nToo busy."}} = Task.await(call)
  end

  test "search with a named provider asks no other and gives its error word for word", ctx do
    socket = connect_extension("com.example.web")
    call = start_call(ctx, WebSearch, %{"query" => "ducks", "provider" => "perplexity"})
    list(socket, [provider("grok", [:search]), provider("perplexity", [:search])])

    assert %{"provider" => "perplexity"} = answer(socket, "web/search", error("Too busy."))
    assert {:error, %{"message" => "Too busy."}} = Task.await(call)
  end

  test "of two Extensions with one name, the first identifier's is used", ctx do
    second = connect_extension("com.example.b")
    first = connect_extension("com.example.a")
    call = start_call(ctx, WebSearch, %{"query" => "ducks", "provider" => "grok"})
    list(second, [provider("grok", [:search])])
    list(first, [provider("grok", [:search])])

    answer(first, "web/search", %{"result" => %{"results" => []}})
    assert Task.await(call) == {:ok, %{"results" => [], "provider" => "grok"}}
  end

  test "say when no provider can do it or has that name", ctx do
    socket = connect_extension("com.example.web")

    for {args, message} <- [
          {%{"url" => @url}, "No web provider is available now"},
          {%{"url" => @url, "provider" => "grok"}, "No web provider for this is named grok"}
        ] do
      call = start_call(ctx, WebFetch, args)
      list(socket, [provider("grok", [:search])])
      assert {:error, %{"message" => ^message}} = Task.await(call)
    end
  end

  test "fetch gives the page's text, or the file the Extension wrote", ctx do
    socket = connect_extension("com.example.web")

    for content <- [%{"text" => "Quack."}, %{"path" => "pages/ducks.md"}] do
      call = start_call(ctx, WebFetch, %{"url" => @url})
      list(socket, [provider("grok", [:search]), provider("reader", [:fetch])])
      page = Map.put(content, "title", "Ducks")

      assert answer(socket, "web/fetch", %{"result" => page}) ==
               %{"workbenchId" => ctx.workbench_id, "url" => @url, "provider" => "reader"}

      assert Task.await(call) == {:ok, Map.put(page, "provider", "reader")}
    end
  end
end

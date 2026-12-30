defmodule MataraWeb.WorkItemMcp.Tools.DecideTest do
  use MataraWeb.WorkItemMcpCase, async: false

  import ExUnit.CaptureLog

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Execution.Workbenches
  alias Matara.Extensions
  alias Matara.Ids
  alias MataraWeb.ScriptedExtension
  alias MataraWeb.WorkItemMcp.InProcess
  alias MataraWeb.WorkItemMcp.Tools.Decide

  @questions %{
    "a_matches" => %{
      "type" => "noul",
      "instructions" => "Is this the same product as the reference?",
      "files" => ["candidates/a.jpg"]
    },
    "department" => %{
      "type" => "choice",
      "instructions" => "Who should handle it?",
      "criteria" => %{"billing" => "money matters", "support" => "product problems"}
    },
    "anger" => %{
      "type" => "score",
      "instructions" => "How angry is the customer?",
      "criteria" => ["calm", "annoyed", "furious"]
    }
  }
  @answers %{
    "a_matches" => %{"noul" => 0.93},
    "department" => %{
      "choice" => "billing",
      "confidence" => 0.88,
      "probabilities" => %{"billing" => 0.88, "support" => 0.12}
    },
    "anger" => %{"refused" => "No customer is in the state."}
  }
  @ask %{"state" => "Reference product photo.", "questions" => @questions}
  @none_available "No decision provider is available on this installation now. You can report this if you cannot complete your Work Item without it."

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

  defp connect_extension(identifier) do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    attrs = %{"title" => identifier, "websocket_url" => ScriptedExtension.start!()}
    {:ok, _extension} = Extensions.register(owner, identifier, attrs)

    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    assert_receive {:extension_faults, [_unavailable]}, 2_000
    ScriptedExtension.answer_initialize(socket, request, %{"decisionProviders" => true})
    assert_receive {:extension_faults, []}, 2_000
    socket
  end

  defp provider(name, accepts \\ [:images]),
    do: %{"name" => name, "images" => :images in accepts, "video" => :video in accepts}

  defp answer(socket, method, answer) do
    assert_receive {:from_matara, ^socket,
                    %{"method" => ^method, "id" => id, "params" => params}},
                   2_000

    ScriptedExtension.push(socket, Map.merge(%{"jsonrpc" => "2.0", "id" => id}, answer))
    params
  end

  defp list(socket, providers),
    do: answer(socket, "decisionProvider/list", %{"result" => %{"providers" => providers}})

  defp error(message), do: %{"error" => %{"code" => -32_603, "message" => message}}

  defp start_call(ctx, args), do: Task.async(fn -> call_tool(Decide, ctx.supplier, args) end)

  defp start_listing(ctx) do
    Task.async(fn ->
      {:ok, %{"tools" => tools}} =
        InProcess.handle_request(ctx.supplier, %{"method" => "tools/list", "params" => %{}})

      Enum.find(tools, &(&1["name"] == "decide"))
    end)
  end

  test "is always offered, and names the providers available now with what each accepts", ctx do
    assert %{"description" => description, "inputSchema" => schema} =
             Task.await(start_listing(ctx))

    assert description =~ "No provider is available now."
    assert Enum.sort(schema["required"]) == ~w(questions state)

    assert %{"required" => required, "properties" => %{"type" => %{"enum" => types}}} =
             schema["properties"]["questions"]["additionalProperties"]

    assert Enum.sort(required) == ~w(instructions type)
    assert types == ~w(noul choice score)

    socket = connect_extension("com.example.decisions")
    listing = start_listing(ctx)

    list(socket, [
      provider("openai", [:images, :video]),
      provider("jev"),
      provider("plain", [])
    ])

    assert Task.await(listing)["description"] =~
             "Providers available now: jev (images), openai (images, video), plain (text only)."
  end

  test "says that no provider is available, without any Extension too", ctx do
    for args <- [@ask, Map.put(@ask, "provider", "jev")] do
      assert {:error, %{"message" => @none_available}} = call_tool(Decide, ctx.supplier, args)
    end
  end

  test "an Extension that cannot list its providers hides none of the others'", ctx do
    broken = connect_extension("com.example.broken")
    working = connect_extension("com.example.working")

    log =
      capture_log(fn ->
        listing = start_listing(ctx)
        answer(broken, "decisionProvider/list", error("Out of order."))
        list(working, [provider("jev")])
        assert Task.await(listing)["description"] =~ "Providers available now: jev (images)."
      end)

    assert log =~ "com.example.broken: Out of order."
  end

  test "asks the first provider by name and says who decided", ctx do
    socket = connect_extension("com.example.decisions")
    call = start_call(ctx, Map.put(@ask, "files", ["inputs/reference.jpg"]))
    list(socket, [provider("openai"), provider("jev")])

    assert answer(socket, "decision/decide", %{"result" => %{"answers" => @answers}}) == %{
             "workbenchId" => ctx.workbench_id,
             "state" => "Reference product photo.",
             "files" => ["inputs/reference.jpg"],
             "questions" => @questions,
             "provider" => "jev"
           }

    assert Task.await(call) == {:ok, %{"answers" => @answers, "provider" => "jev"}}
  end

  test "gives a provider's error word for word and asks no other", ctx do
    socket = connect_extension("com.example.decisions")
    call = start_call(ctx, @ask)
    list(socket, [provider("jev"), provider("openai")])

    assert %{"provider" => "jev", "files" => []} =
             answer(socket, "decision/decide", error("candidates/a.jpg is not a picture."))

    assert {:error, %{"message" => "candidates/a.jpg is not a picture."}} = Task.await(call)
    refute_received {:from_matara, _socket, %{"method" => "decision/decide"}}
  end

  test "asks the provider the agent names, or says none has that name", ctx do
    socket = connect_extension("com.example.decisions")
    call = start_call(ctx, Map.put(@ask, "provider", "openai"))
    list(socket, [provider("jev"), provider("openai")])

    assert %{"provider" => "openai"} =
             answer(socket, "decision/decide", %{"result" => %{"answers" => @answers}})

    assert {:ok, %{"provider" => "openai"}} = Task.await(call)

    call = start_call(ctx, Map.put(@ask, "provider", "oracle"))
    list(socket, [provider("jev")])
    assert {:error, %{"message" => "No decision provider is named oracle"}} = Task.await(call)
  end

  test "of two Extensions with one name, the first identifier's is used", ctx do
    second = connect_extension("com.example.b")
    first = connect_extension("com.example.a")
    call = start_call(ctx, @ask)
    list(second, [provider("jev")])
    list(first, [provider("jev")])

    answer(first, "decision/decide", %{"result" => %{"answers" => @answers}})
    assert {:ok, %{"provider" => "jev"}} = Task.await(call)
  end

  test "refuses a question whose criteria do not fit its type, and asks no Extension", ctx do
    connect_extension("com.example.decisions")

    for {question, message} <- [
          {%{"type" => "choice"},
           "Question q: a choice needs criteria, a map of each option to what it means"},
          {%{"type" => "choice", "criteria" => ["billing", "support"]},
           "Question q: a choice needs criteria, a map of each option to what it means"},
          {%{"type" => "score", "criteria" => %{"calm" => "at ease"}},
           "Question q: a score needs criteria, the list of its levels from lowest to highest"},
          {%{"type" => "noul", "criteria" => ["yes", "no"]},
           "Question q: a noul takes no criteria"}
        ] do
      questions = %{"q" => Map.put(question, "instructions", "Which?")}
      args = %{"state" => "A message.", "questions" => questions}
      assert {:error, %{"message" => ^message}} = call_tool(Decide, ctx.supplier, args)
    end

    assert {:error, %{"message" => "Ask at least one question"}} =
             call_tool(Decide, ctx.supplier, %{"state" => "A message.", "questions" => %{}})

    refute_received {:from_matara, _socket, %{"method" => "decisionProvider/list"}}
  end
end

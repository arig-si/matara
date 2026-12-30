defmodule MataraWeb.WorkItemMcp.Tools.MediaToolsTest do
  use MataraWeb.WorkItemMcpCase, async: false

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Execution.Workbenches
  alias Matara.Extensions
  alias Matara.Extensions.Extension
  alias Matara.Ids
  alias Matara.Repo
  alias MataraWeb.ScriptedExtension
  alias MataraWeb.WorkItemMcp.InProcess
  alias MataraWeb.WorkItemMcp.Tools.GenerateMedia
  alias MataraWeb.WorkItemMcp.Tools.GetMediaModel
  alias MataraWeb.WorkItemMcp.Tools.ListMediaModels

  @identifier "com.example.painter"
  @model "painter/paint/v1"
  @input_schema %{"type" => "object", "required" => ["prompt"]}
  @details %{"inputSchema" => @input_schema, "returns" => "One PNG."}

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

  defp connect_extension(identifier \\ @identifier) do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    url = ScriptedExtension.start!()
    title = identifier |> String.split(".") |> List.last()
    attrs = %{"title" => title, "websocket_url" => url}
    {:ok, _extension} = Extensions.register(owner, identifier, attrs)

    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    assert_receive {:extension_faults, [_unavailable]}, 2_000
    ScriptedExtension.answer_initialize(socket, request, %{"mediaModels" => true})
    assert_receive {:extension_faults, []}, 2_000
    socket
  end

  defp offered(ctx) do
    {:ok, %{"tools" => tools}} =
      InProcess.handle_request(ctx.supplier, %{"method" => "tools/list", "params" => %{}})

    for %{"name" => name} <- tools, name =~ "media", do: name
  end

  defp start_call(ctx, tool, args), do: Task.async(fn -> call_tool(tool, ctx.supplier, args) end)

  defp answer(method, answer) do
    assert_receive {:from_matara, socket, %{"method" => ^method, "id" => id, "params" => params}},
                   2_000

    ScriptedExtension.push(socket, Map.merge(%{"jsonrpc" => "2.0", "id" => id}, answer))
    params
  end

  test "are offered while an Extension with media models is connected", ctx do
    assert offered(ctx) == []

    socket = connect_extension()
    assert Enum.sort(offered(ctx)) == ~w(generate_media get_media_model list_media_models)

    ScriptedExtension.disconnect(socket)
    assert_receive {:extension_faults, [_unavailable]}, 2_000
    assert offered(ctx) == []
  end

  test "list the models of a kind under the Extension's handle", ctx do
    connect_extension()
    call = start_call(ctx, ListMediaModels, %{"kind" => "3d", "query" => "stone"})
    model = %{"name" => "paint/v1", "kind" => "3d", "description" => "Statues."}

    assert answer("mediaModel/list", %{"result" => %{"models" => [model]}}) ==
             %{"kind" => "3d", "query" => "stone"}

    assert {:ok, %{"models" => [listed]} = page} = Task.await(call)
    assert listed == %{"model" => @model, "kind" => "3d", "description" => "Statues."}
    refute is_map_key(page, "next_cursor")
  end

  test "list takes from every Extension in turn and goes on where it stopped", ctx do
    many = connect_extension("com.example.many")
    few = connect_extension("com.example.few")

    models = fn range ->
      for n <- range, do: %{"name" => "m#{n}", "kind" => "image", "description" => "Model."}
    end

    pages = %{
      {many, nil} => %{"models" => models.(1..30), "nextCursor" => "p2"},
      {many, "p2"} => %{"models" => models.(31..32)},
      {few, nil} => %{"models" => models.(1..2)}
    }

    list = fn args, asked ->
      call = start_call(ctx, ListMediaModels, args)

      for _request <- 1..asked do
        assert_receive {:from_matara, socket,
                        %{"method" => "mediaModel/list", "id" => id} = request},
                       2_000

        result = pages[{socket, request["params"]["cursor"]}]
        ScriptedExtension.push(socket, %{"jsonrpc" => "2.0", "id" => id, "result" => result})
      end

      {:ok, page} = Task.await(call)
      {Enum.map(page["models"], & &1["model"]), page["next_cursor"]}
    end

    {first, cursor} = list.(%{}, 2)
    assert length(first) == 25

    assert Enum.take(first, 5) ==
             ~w(few/m1 many/m1 few/m2 many/m2 many/m3)

    {second, cursor} = list.(%{"cursor" => cursor}, 1)
    assert second == Enum.map(24..30, &"many/m#{&1}")

    assert {["many/m31", "many/m32"], nil} =
             list.(%{"cursor" => cursor}, 1)
  end

  test "list refuses a cursor it did not give", ctx do
    connect_extension()

    assert {:error, %{"message" => "The cursor is not one list_media_models gave"}} =
             call_tool(ListMediaModels, ctx.supplier, %{"cursor" => "2"})
  end

  test "list says why an Extension's models are missing", ctx do
    connect_extension()
    call = start_call(ctx, ListMediaModels, %{})
    answer("mediaModel/list", %{"error" => %{"code" => -32_603, "message" => "Not signed in."}})

    assert {:ok, %{"models" => [], "errors" => ["Not signed in."]}} = Task.await(call)
  end

  test "give a model's own input schema", ctx do
    connect_extension()
    call = start_call(ctx, GetMediaModel, %{"model" => @model})

    assert answer("mediaModel/get", %{"result" => @details}) == %{"model" => "paint/v1"}

    assert {:ok, %{"input_schema" => @input_schema, "returns" => "One PNG."}} = Task.await(call)
  end

  test "send the input as written and give the files and data", ctx do
    connect_extension()
    input = %{"prompt" => "A cat", "shots" => [%{"seconds" => 3}]}
    args = %{"model" => @model, "input" => input, "folder" => "art"}
    call = start_call(ctx, GenerateMedia, args)

    files = [%{"path" => "art/cat.png", "mediaType" => "image/png"}]
    result = %{"files" => files, "data" => %{"draft_id" => "d1"}}

    assert answer("media/generate", %{"result" => result}) == %{
             "workbenchId" => ctx.workbench_id,
             "model" => "paint/v1",
             "input" => input,
             "folder" => "art"
           }

    assert {:ok, %{"files" => [file], "data" => %{"draft_id" => "d1"}}} = Task.await(call)
    assert file == %{"path" => "art/cat.png", "media_type" => "image/png"}
  end

  test "give the agent the Extension's reason", ctx do
    connect_extension()
    args = %{"model" => @model, "input" => %{"prompt" => "A cat"}}
    call = start_call(ctx, GenerateMedia, args)
    error = %{"code" => -32_603, "message" => "The prompt was refused by the content filter."}

    assert %{"folder" => "generated/" <> _} = answer("media/generate", %{"error" => error})

    assert {:error, %{"message" => "The prompt was refused by the content filter."}} =
             Task.await(call)
  end

  test "leave out the models of an Extension without a handle", ctx do
    connect_extension()
    Repo.update_all(Extension, set: [handle: nil])

    assert offered(ctx) == []

    assert {:ok, %{"models" => []}} = call_tool(ListMediaModels, ctx.supplier, %{})

    assert {:error, %{"message" => "No media model is named painter/paint/v1"}} =
             call_tool(GetMediaModel, ctx.supplier, %{"model" => @model})
  end

  test "say when no model has that name", ctx do
    connect_extension()

    assert {:error, %{"message" => "No media model is named paint-9"}} =
             call_tool(GetMediaModel, ctx.supplier, %{"model" => "paint-9"})
  end
end

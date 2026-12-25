defmodule MataraWeb.WorkItemMcp.Tools.MediaToolsTest do
  use MataraWeb.WorkItemMcpCase, async: false

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Execution.Workbenches
  alias Matara.Extensions
  alias Matara.Ids
  alias MataraWeb.ScriptedExtension
  alias MataraWeb.WorkItemMcp.InProcess
  alias MataraWeb.WorkItemMcp.Tools.GenerateMedia
  alias MataraWeb.WorkItemMcp.Tools.GetMediaModel
  alias MataraWeb.WorkItemMcp.Tools.ListMediaModels

  @identifier "com.example.painter"
  @model "com.example.painter/paint/v1"
  @input_schema %{
    "type" => "object",
    "required" => ["prompt"],
    "additionalProperties" => false,
    "properties" => %{
      "prompt" => %{"type" => "string"},
      "shots" => %{
        "type" => "array",
        "items" => %{"type" => "object", "properties" => %{"seconds" => %{"type" => "integer"}}}
      }
    }
  }
  @details %{"inputSchema" => @input_schema, "returns" => "One PNG."}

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

  defp connect_extension do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    url = ScriptedExtension.start!()
    attrs = %{"title" => "Painter", "websocket_url" => url}
    {:ok, _extension} = Extensions.register(owner, @identifier, attrs)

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

  test "list the models of a kind under the Extension's identifier", ctx do
    connect_extension()
    call = start_call(ctx, ListMediaModels, %{"kind" => "image"})
    model = %{"name" => "paint/v1", "kind" => "image", "description" => "Paintings."}

    assert answer("mediaModel/list", %{"result" => %{"models" => [model]}}) ==
             %{"kind" => "image"}

    assert {:ok, %{"models" => [listed], "errors" => []}} = Task.await(call)
    assert listed == %{"model" => @model, "kind" => "image", "description" => "Paintings."}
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
    answer("mediaModel/get", %{"result" => @details})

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

  test "say what in the input does not fit, without asking the Extension", ctx do
    connect_extension()
    input = %{"aspct" => "1:1", "shots" => [%{"seconds" => "x"}]}
    call = start_call(ctx, GenerateMedia, %{"model" => @model, "input" => input})
    answer("mediaModel/get", %{"result" => @details})

    assert {:error, %{"code" => "invalid_input", "fields" => fields}} = Task.await(call)
    assert fields["input/shots/0/seconds"] == ["value is not of type integer"]
    assert Enum.any?(fields["input"], &(&1 =~ "prompt"))
    assert is_map_key(fields, "input/aspct")
    refute_received {:from_matara, _socket, %{"method" => "media/generate"}}
  end

  test "give the agent the Extension's reason", ctx do
    connect_extension()
    args = %{"model" => @model, "input" => %{"prompt" => "A cat"}}
    call = start_call(ctx, GenerateMedia, args)
    answer("mediaModel/get", %{"result" => @details})
    error = %{"code" => -32_603, "message" => "The prompt was refused by the content filter."}

    assert %{"folder" => "generated/" <> _} = answer("media/generate", %{"error" => error})

    assert {:error, %{"message" => "The prompt was refused by the content filter."}} =
             Task.await(call)
  end

  test "say when no model has that name", ctx do
    connect_extension()

    assert {:error, %{"message" => "No media model is named paint-9"}} =
             call_tool(GetMediaModel, ctx.supplier, %{"model" => "paint-9"})
  end
end

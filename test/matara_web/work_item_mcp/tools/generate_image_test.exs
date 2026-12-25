defmodule MataraWeb.WorkItemMcp.Tools.GenerateImageTest do
  use MataraWeb.WorkItemMcpCase, async: false

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Execution.Workbenches
  alias Matara.Extensions
  alias Matara.Ids
  alias MataraWeb.ScriptedExtension
  alias MataraWeb.WorkItemMcp.InProcess
  alias MataraWeb.WorkItemMcp.Tools.GenerateImage

  @identifier "com.example.painter"
  @models [
    %{
      "name" => "paint-1",
      "output" => "image",
      "parameters" => %{"aspectRatio" => ["1:1", "16:9"], "resolution" => ["1K"]}
    },
    %{"name" => "paint-2", "output" => "image"}
  ]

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

  defp connect_extension(models) do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    url = ScriptedExtension.start!()
    attrs = %{"title" => "Painter", "websocket_url" => url}
    {:ok, _extension} = Extensions.register(owner, @identifier, attrs)

    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    assert_receive {:extension_faults, [_unavailable]}, 2_000
    ScriptedExtension.answer_initialize(socket, request, %{"models" => models})
    assert_receive {:extension_faults, []}, 2_000
    socket
  end

  defp offered(ctx) do
    {:ok, %{"tools" => tools}} =
      InProcess.handle_request(ctx.supplier, %{"method" => "tools/list", "params" => %{}})

    Enum.find(tools, &(&1["name"] == "generate_image"))
  end

  defp generate(ctx, args, answer) do
    task = Task.async(fn -> call_tool(GenerateImage, ctx.supplier, args) end)

    assert_receive {:from_matara, socket,
                    %{"method" => "image/generate", "id" => id, "params" => params}},
                   2_000

    ScriptedExtension.push(socket, Map.merge(%{"jsonrpc" => "2.0", "id" => id}, answer))
    {params, Task.await(task)}
  end

  test "is offered while an image model is available, with what each supports", ctx do
    refute offered(ctx)

    socket = connect_extension(@models)

    assert offered(ctx)["description"] =~ """
           Available models:
           - paint-1; aspect 1:1, 16:9; resolution 1K
           - paint-2\
           """

    ScriptedExtension.disconnect(socket)
    assert_receive {:extension_faults, [_unavailable]}, 2_000
    refute offered(ctx)
  end

  test "asks the Extension for the image and gives its path", ctx do
    connect_extension(@models)

    args = %{
      "prompt" => "A cat",
      "aspect" => "16:9",
      "resolution" => "1K",
      "path" => "images/cat",
      "model" => "paint-2"
    }

    result = %{"path" => "images/cat.png", "mediaType" => "image/png", "warnings" => []}

    assert {params, {:ok, %{"path" => "images/cat.png"}}} =
             generate(ctx, args, %{"result" => result})

    assert params == %{
             "workbenchId" => ctx.workbench_id,
             "model" => "paint-2",
             "prompt" => "A cat",
             "aspectRatio" => "16:9",
             "resolution" => "1K",
             "path" => "images/cat"
           }
  end

  test "takes the first model and a path of its own when none is given", ctx do
    connect_extension(@models)

    assert {%{"model" => "paint-1", "path" => "images/" <> _} = params, {:ok, _}} =
             generate(ctx, %{"prompt" => "A cat"}, %{"result" => %{"path" => "images/x.png"}})

    refute is_map_key(params, "aspectRatio")
  end

  test "gives the agent the Extension's reason", ctx do
    connect_extension(@models)
    error = %{"code" => -32_603, "message" => "The prompt was refused by the content filter."}

    assert {_params, {:error, %{"message" => "The prompt was refused by the content filter."}}} =
             generate(ctx, %{"prompt" => "A cat"}, %{"error" => error})
  end

  test "says when the model is not available", ctx do
    connect_extension(@models)

    assert {:error, %{"message" => "No image model is named paint-9"}} =
             call_tool(GenerateImage, ctx.supplier, %{"prompt" => "A cat", "model" => "paint-9"})
  end
end

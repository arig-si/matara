defmodule Matara.Execution.Acp do
  @moduledoc "The ACP conversation as pure functions: a stored record and a message in, a record, messages to send and effects out."

  alias ACP.SessionSettings
  alias JSONRPC.Error
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result
  alias Matara.Execution.ConversationRecord
  alias Matara.Execution.Numbering

  defmodule Step do
    @moduledoc false
    @enforce_keys [:record]
    defstruct [:record, out: [], effects: []]
  end

  @cwd "/workspace"
  @server "matara"
  @max_line 7_900_000
  @stop_window to_timeout(minute: 10)
  @max_stops 2

  def begin(%ConversationRecord{} = record) do
    intro = if record.intro == :restarted, do: :restarted, else: :first

    %Step{record: %{record | intro: intro, phase: :initializing}}
    |> request("initialize", %{protocolVersion: 1, clientCapabilities: %{}}, :initialize)
    |> number()
  end

  def receive_message(%ConversationRecord{} = record, seq, text, context) do
    case Numbering.accept(record, seq) do
      :duplicate ->
        :duplicate

      :gap ->
        :gap

      :next ->
        step = %Step{record: %{record | received: seq}}
        {:ok, step |> handle_text(text, context) |> number()}
    end
  end

  def prompt(%ConversationRecord{} = record, text, intro?) do
    cond do
      intro? and is_nil(record.intro) ->
        {:error, :already_introduced}

      byte_size(text) > @max_line - 1_000 ->
        {:error, :too_large}

      record.phase == :ready and is_nil(record.request_id) ->
        record = %{
          record
          | turns: record.turns + 1,
            intro: if(intro?, do: nil, else: record.intro)
        }

        step =
          %Step{record: record}
          |> request(
            "session/prompt",
            %{sessionId: record.session_id, prompt: [%{type: "text", text: text}]},
            :prompt
          )
          |> number()

        {:ok, step}

      true ->
        {:error, :busy}
    end
  end

  def answer(%ConversationRecord{} = record, key, reply) do
    case Map.pop(record.pending_tools, key) do
      {nil, _tools} ->
        {:error, :unknown_request}

      {%{"id" => id}, tools} ->
        {:ok, %Step{record: %{record | pending_tools: tools}} |> respond(id, reply) |> number()}
    end
  end

  def permission(%{"options" => options}) when is_list(options) do
    option =
      Enum.find(options, &(&1["kind"] == "allow_once")) ||
        Enum.find(options, &(&1["kind"] == "allow_always"))

    if option, do: {:selected, option["optionId"]}, else: :cancelled
  end

  def permission(_params), do: :cancelled

  def restarted(%ConversationRecord{} = record, stops) do
    %{
      record
      | phase: :start,
        intro: :restarted,
        sent: 0,
        received: 0,
        next_request: 1,
        request_id: nil,
        request_kind: nil,
        pending_tools: %{},
        stops: stops,
        resumable: false,
        system_in_prompt: false,
        session_capabilities: %{},
        generation: record.generation + 1
    }
  end

  def restart_allowed(%ConversationRecord{} = record, now) do
    stops = Enum.filter(record.stops, &(now - &1 < @stop_window))
    if length(stops) >= @max_stops, do: {:error, :too_many_stops}, else: {:ok, stops}
  end

  defp handle_text(step, text, context) do
    with {:ok, decoded} <- JSONRPC.decode(text),
         {:ok, message} <- JSONRPC.parse(decoded) do
      handle_message(step, message, context)
    else
      _invalid -> step
    end
  end

  defp handle_message(step, %Result{id: id, result: result}, context),
    do: answered(step, id, {:ok, result}, context)

  defp handle_message(step, %Error{id: id} = error, context),
    do: answered(step, id, {:error, error}, context)

  defp handle_message(step, %Request{id: id, method: "mcp/message", params: params}, _context) do
    key = "#{step.record.generation}:#{id}"
    tools = Map.put(step.record.pending_tools, key, %{"id" => id, "params" => params})
    step |> put(pending_tools: tools) |> effect({:tool_request, key, params})
  end

  defp handle_message(
         step,
         %Request{id: id, method: "session/request_permission", params: params},
         _context
       ), do: respond(step, id, permission(params))

  defp handle_message(step, %Request{id: id}, _context),
    do: respond(step, id, {:error, -32_601, "Method not found"})

  defp handle_message(
         step,
         %Notification{
           method: "session/update",
           params: %{"update" => %{"sessionUpdate" => "usage_update", "cost" => cost}}
         },
         _context
       ), do: effect(step, {:cost, cost})

  defp handle_message(step, %Notification{}, _context), do: step

  defp answered(%Step{record: %{request_id: id, request_kind: kind}} = step, id, outcome, context)
       when not is_nil(id),
       do: step |> put(request_id: nil, request_kind: nil) |> on_answer(kind, outcome, context)

  defp answered(step, _id, _outcome, _context), do: step

  defp on_answer(step, :initialize, {:ok, %{"protocolVersion" => 1} = result}, context) do
    capabilities = result["agentCapabilities"] || %{}
    session = capabilities["sessionCapabilities"] || %{}

    if get_in(capabilities, ["mcpCapabilities", "acp"]) == true do
      step
      |> put(resumable: session["resume"] not in [nil, false], session_capabilities: session)
      |> begin_session(context)
    else
      fail(step, :mcp_unsupported)
    end
  end

  defp on_answer(step, :initialize, _other, _context),
    do: fail(step, {:rpc, :initialize, :invalid})

  defp on_answer(step, :session, {:ok, result}, context) do
    session_id = result["sessionId"] || step.record.session_id

    if is_binary(session_id) do
      step
      |> put(session_id: session_id, phase: :configuring)
      |> configure(result["configOptions"], context)
    else
      fail(step, {:rpc, :session, :invalid})
    end
  end

  defp on_answer(step, :configure, {:ok, result}, context) do
    model = context.settings["model"]

    if is_nil(result["configOptions"]) or confirmed?(result["configOptions"], model),
      do: ready(step),
      else:
        fail(step, {:unsupported, "Agent could not confirm the requested model config option"})
  end

  defp on_answer(step, :prompt, {:ok, %{"stopReason" => "end_turn"}}, _context),
    do: effect(step, {:turn_ended, :ok})

  defp on_answer(step, :prompt, {:ok, result}, _context),
    do: effect(step, {:turn_ended, {:failed, {:incomplete, result["stopReason"]}}})

  defp on_answer(step, :prompt, {:error, %Error{code: code, message: message}}, _context),
    do: effect(step, {:turn_ended, {:failed, {:rpc, code, message}}})

  defp on_answer(step, kind, {:error, %Error{code: code, message: message}}, _context),
    do: fail(step, {:rpc, kind, code, message})

  defp on_answer(step, kind, {:ok, _other}, _context), do: fail(step, {:rpc, kind, :invalid})

  defp begin_session(step, context) do
    record = step.record
    mcp = [%{type: "acp", name: @server, serverId: @server}]

    if record.intro == :restarted and record.resumable and is_binary(record.session_id) do
      request(
        step,
        "session/resume",
        %{sessionId: record.session_id, cwd: @cwd, mcpServers: mcp},
        :session
      )
    else
      {params, prepend} =
        SessionSettings.new_session_request(
          %SessionSettings{system_prompt: context.system},
          record.session_capabilities,
          %{cwd: @cwd, mcpServers: mcp}
        )

      step
      |> put(system_in_prompt: prepend != nil, reported_nano: 0)
      |> request("session/new", params, :session)
    end
  end

  defp configure(step, config_options, context) do
    model = context.settings["model"]

    cond do
      not is_binary(model) -> ready(step)
      confirmed?(config_options, model) -> ready(step)
      true -> select_model(step, config_options, model)
    end
  end

  defp select_model(step, nil, model) do
    params = %{sessionId: step.record.session_id, configId: "model", type: "select", value: model}
    request(step, "session/set_config_option", params, :configure)
  end

  defp select_model(step, config_options, model) do
    option = model_option(config_options)

    if option && offered?(option["options"], model) do
      params = %{
        sessionId: step.record.session_id,
        configId: option["id"],
        type: "select",
        value: model
      }

      request(step, "session/set_config_option", params, :configure)
    else
      fail(step, {:unsupported, "Agent could not confirm the requested model config option"})
    end
  end

  defp model_option(options) when is_list(options),
    do: Enum.find(options, &(&1["category"] == "model" and &1["type"] == "select"))

  defp model_option(_options), do: nil

  defp confirmed?(options, model), do: match?(%{"currentValue" => ^model}, model_option(options))

  defp offered?(options, value) when is_list(options) do
    Enum.any?(options, fn
      %{"value" => ^value} -> true
      %{"options" => group} -> offered?(group, value)
      _other -> false
    end)
  end

  defp offered?(_options, _value), do: false

  defp ready(step) do
    step = put(step, phase: :ready)

    effect(
      step,
      {:ready,
       %{
         intro: step.record.intro,
         prepend_system?: step.record.system_in_prompt,
         reported: step.record.reported_nano
       }}
    )
  end

  defp fail(step, reason), do: effect(step, {:failed, reason})

  defp request(step, method, params, kind) do
    id = step.record.next_request
    line = JSONRPC.encode(%Request{id: id, method: method, params: params})

    step
    |> put(next_request: id + 1, request_id: id, request_kind: kind)
    |> queue(line)
  end

  defp respond(step, id, {:mcp, result}) do
    line = JSONRPC.encode(%Result{id: id, result: %{result: result}})

    if byte_size(line) > @max_line,
      do: respond(step, id, {:error, -32_603, "The tool result is too large to send"}),
      else: queue(step, line)
  end

  defp respond(step, id, :cancelled),
    do: queue(step, JSONRPC.encode(%Result{id: id, result: %{outcome: %{outcome: "cancelled"}}}))

  defp respond(step, id, {:selected, option_id}) do
    result = %{outcome: %{outcome: "selected", optionId: option_id}}
    queue(step, JSONRPC.encode(%Result{id: id, result: result}))
  end

  defp respond(step, id, {:error, code, message}),
    do: queue(step, JSONRPC.encode(%Error{id: id, code: code, message: message}))

  defp queue(step, line), do: %{step | out: [line | step.out]}
  defp effect(step, effect), do: %{step | effects: [effect | step.effects]}
  defp put(step, changes), do: %{step | record: struct(step.record, changes)}

  defp number(%Step{record: record, out: out, effects: effects}) do
    {record, numbered} = Numbering.number(record, Enum.reverse(out))
    %Step{record: record, out: numbered, effects: Enum.reverse(effects)}
  end
end

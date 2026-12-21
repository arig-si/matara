defmodule Matara.Execution.Acp do
  @moduledoc "The ACP link to an agent as pure functions: a stored link and a message in, a link, messages to send and effects out."

  alias ACP.SessionSettings
  alias JSONRPC.Error
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result
  alias Matara.Execution.AcpLink
  alias Matara.Execution.MessageNumbers

  defmodule Step do
    @moduledoc false
    @enforce_keys [:link]
    defstruct [:link, out: [], effects: []]
  end

  @cwd "/workspace"
  @server "matara"
  @max_line 7_900_000
  @stop_window to_timeout(minute: 10)
  @max_stops 2

  def begin(%AcpLink{} = link) do
    %Step{link: %{link | handshake_state: :initializing}}
    |> request("initialize", %{protocolVersion: 1, clientCapabilities: %{}}, :initialize)
    |> number()
  end

  def receive_message(%AcpLink{} = link, seq, text, context) do
    case MessageNumbers.accept(link, seq) do
      :duplicate ->
        :duplicate

      :gap ->
        :gap

      :next ->
        step = %Step{link: %{link | received: seq}}
        {:ok, step |> handle_text(text, context) |> number()}
    end
  end

  def prompt(%AcpLink{} = link, text, opening?) do
    cond do
      opening? and link.turns > 0 ->
        {:error, :opening_sent}

      byte_size(text) > @max_line - 1_000 ->
        {:error, :too_large}

      link.handshake_state == :done and is_nil(link.request_id) ->
        link = %{link | turns: link.turns + 1}

        step =
          %Step{link: link}
          |> request(
            "session/prompt",
            %{sessionId: link.session_id, prompt: [%{type: "text", text: text}]},
            :prompt
          )
          |> number()

        {:ok, step}

      true ->
        {:error, :busy}
    end
  end

  def answer(%AcpLink{} = link, key, reply) do
    case Map.pop(link.pending_tools, key) do
      {nil, _tools} ->
        {:error, :unknown_request}

      {%{"id" => id}, tools} ->
        {:ok, %Step{link: %{link | pending_tools: tools}} |> respond(id, reply) |> number()}
    end
  end

  def permission(%{"options" => options}) when is_list(options) do
    option =
      Enum.find(options, &(&1["kind"] == "allow_once")) ||
        Enum.find(options, &(&1["kind"] == "allow_always"))

    if option, do: {:selected, option["optionId"]}, else: :cancelled
  end

  def permission(_params), do: :cancelled

  def restarted(%AcpLink{} = link, stops) do
    %{
      link
      | handshake_state: :not_started,
        turns: 0,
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
        generation: link.generation + 1
    }
  end

  def restart_allowed(%AcpLink{} = link, now) do
    stops = Enum.filter(link.stops, &(now - &1 < @stop_window))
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
    key = "#{step.link.generation}:#{id}"
    tools = Map.put(step.link.pending_tools, key, %{"id" => id, "params" => params})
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

  defp answered(%Step{link: %{request_id: id, request_kind: kind}} = step, id, outcome, context)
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
    session_id = result["sessionId"] || step.link.session_id

    if is_binary(session_id) do
      step
      |> put(session_id: session_id, handshake_state: :configuring)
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
    link = step.link
    mcp = [%{type: "acp", name: @server, serverId: @server}]

    if link.generation > 0 and link.resumable and is_binary(link.session_id) do
      request(
        step,
        "session/resume",
        %{sessionId: link.session_id, cwd: @cwd, mcpServers: mcp},
        :session
      )
    else
      {params, prepend} =
        SessionSettings.new_session_request(
          %SessionSettings{system_prompt: context.system},
          link.session_capabilities,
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
    params = %{sessionId: step.link.session_id, configId: "model", type: "select", value: model}
    request(step, "session/set_config_option", params, :configure)
  end

  defp select_model(step, config_options, model) do
    option = model_option(config_options)

    if option && offered?(option["options"], model) do
      params = %{
        sessionId: step.link.session_id,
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
    step = put(step, handshake_state: :done)

    effect(
      step,
      {:ready,
       %{
         prepend_system?: step.link.system_in_prompt,
         reported: step.link.reported_nano
       }}
    )
  end

  defp fail(step, reason), do: effect(step, {:failed, reason})

  defp request(step, method, params, kind) do
    id = step.link.next_request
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
  defp put(step, changes), do: %{step | link: struct(step.link, changes)}

  defp number(%Step{link: link, out: out, effects: effects}) do
    {link, numbered} = MessageNumbers.number(link, Enum.reverse(out))
    %Step{link: link, out: numbered, effects: Enum.reverse(effects)}
  end
end

defmodule Matara.Execution.Acp do
  @moduledoc "The ACP link to an agent as pure functions: a stored link and a message in, a link, messages to send and effects out."

  alias ACP2.Client
  alias ACP2.Implementation
  alias ACP2.McpServer
  alias ACP2.NewSessionRequest
  alias ACP2.ResumeSessionRequest
  alias ACP2.SystemPrompt
  alias ACP2.TextContent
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
  @null_character "The arguments hold a null character, which cannot be stored. Make the call again without it."
  @stop_window to_timeout(minute: 10)
  @max_stops 2

  def begin(%AcpLink{} = link) do
    version = :matara |> Application.spec(:vsn) |> to_string()
    {client, message} = ACP2.initialize(%Implementation{name: @server, version: version})

    %Step{link: link} |> send_message(client, message) |> number()
  end

  def receive_message(%AcpLink{} = link, seq, text, context) do
    case MessageNumbers.accept(link, seq) do
      :duplicate ->
        :duplicate

      :gap ->
        :gap

      :next ->
        {client, messages, effects} = ACP2.receive_message(link.client, text)
        step = %Step{link: %{link | received: seq, client: client}}
        step = Enum.reduce(messages, step, &queue(&2, JSONRPC.encode(&1)))

        step =
          Enum.reduce(effects, step, fn
            {:state_changed, update}, step -> state_changed(step, link.client.state, update)
            effect, step -> handle_effect(step, effect, context)
          end)

        {:ok, number(step)}
    end
  end

  def prompt(%AcpLink{} = link, prompt) do
    cond do
      byte_size(prompt) > @max_line - 1_000 ->
        {:error, :too_large}

      free?(link) ->
        {:ok, client, message} = ACP2.prompt(link.client, prompt)
        link = %{link | turns: link.turns + 1, turn_state: :prompting}

        {:ok, %Step{link: link} |> send_message(client, message) |> number()}

      true ->
        {:error, :busy}
    end
  end

  def pending_tools(%AcpLink{client: nil}), do: []

  def pending_tools(%AcpLink{client: client} = link),
    do: Enum.map(client.mcp_requests, &{tool_key(link, &1.id), &1})

  def answer(%AcpLink{} = link, key, reply) do
    case List.keyfind(pending_tools(link), key, 0) do
      {_key, request} ->
        {:ok, %Step{link: link} |> answer_tool(request.id, reply) |> number()}

      nil ->
        {:error, :unknown_request}
    end
  end

  def restarted(%AcpLink{} = link, now) do
    %{
      link
      | client: nil,
        ready: false,
        turn_state: after_restart(link.turn_state),
        failed_turns: 0,
        turn_failure: nil,
        sent: 0,
        received: 0,
        stops: recent_stops(link, now) ++ [now],
        generation: link.generation + 1
    }
  end

  defp after_restart(:idle), do: :idle
  defp after_restart(_open), do: :interrupted

  def restart_allowed?(%AcpLink{} = link, now), do: length(recent_stops(link, now)) < @max_stops

  defp recent_stops(link, now), do: Enum.filter(link.stops, &(now - &1 < @stop_window))

  def free?(%AcpLink{ready: true, turn_state: turn, client: %Client{state: :idle}}),
    do: turn != :prompting

  def free?(%AcpLink{}), do: false

  defp state_changed(
         %{link: %{turn_state: :prompting}} = step,
         _previous,
         %{state: :idle} = update
       ), do: turn_ended(step, outcome(update))

  defp state_changed(%{link: %{turn_state: :prompting}} = step, _previous, _update), do: step

  defp state_changed(step, :idle, _update),
    do: step |> unprompted_started() |> effect(:unprompted_started)

  defp state_changed(step, _previous, %{state: :idle}), do: effect(step, :unprompted_ended)
  defp state_changed(step, _previous, _update), do: step

  defp unprompted_started(%{link: %{turn_state: :interrupted}} = step),
    do: put(step, turn_state: :idle)

  defp unprompted_started(step), do: step

  defp outcome(%{stop_reason: :end_turn}), do: :ok

  defp outcome(%{error: %{code: code, message: message}}), do: {:failed, {:rpc, code, message}}

  defp outcome(%{stop_reason: reason}), do: {:failed, {:incomplete, reason}}

  defp turn_ended(step, :ok) do
    step
    |> put(turn_state: :idle, failed_turns: 0, turn_failure: nil)
    |> effect({:turn_ended, :ok})
  end

  defp turn_ended(step, {:failed, cause} = outcome) do
    step
    |> put(
      turn_state: :failed,
      failed_turns: step.link.failed_turns + 1,
      turn_failure: inspect(cause)
    )
    |> effect({:turn_ended, outcome})
  end

  defp handle_effect(step, {:initialized, _capabilities}, context),
    do: open_session(step, context)

  defp handle_effect(step, {:session_ready, session_id, _options}, context),
    do: step |> put(session_id: session_id) |> configure(settings(context))

  defp handle_effect(step, {:config_option_set, name, options}, context) do
    [{^name, value} | rest] = Enum.drop_while(settings(context), &(elem(&1, 0) != name))

    if Enum.any?(options, &match?(%{config_id: ^name, current_value: ^value}, &1)),
      do: configure(step, rest),
      else:
        unsupported(
          step,
          "The agent did not confirm #{inspect(value)} for the setting #{inspect(name)}."
        )
  end

  defp handle_effect(
         step,
         {:request_failed, :initialize, {:unsupported_version, version}},
         _context
       ),
       do:
         unsupported(
           step,
           "The agent speaks ACP version #{version}, and Matara speaks version 2."
         )

  defp handle_effect(step, {:request_failed, method, %JSONRPC.Error{} = error}, _context),
    do: fail(step, {:rpc, method, error.code, error.message})

  defp handle_effect(step, {:request_failed, method, _invalid}, _context),
    do: fail(step, {:rpc, method, :invalid})

  defp handle_effect(step, {:prompt_inserted, _id, _message_id}, _context), do: step

  defp handle_effect(step, {:prompt_rejected, _id, error}, _context),
    do: turn_ended(step, {:failed, {:rpc, error.code, error.message}})

  defp handle_effect(step, {:cost_reported, cost}, _context), do: effect(step, {:cost, cost})

  defp handle_effect(step, {:mcp_requested, id, request}, _context) do
    if null_character?(request.params),
      do: answer_tool(step, id, {:error, -32_602, @null_character}),
      else: effect(step, {:tool_request, tool_key(step.link, id), request})
  end

  defp handle_effect(step, {:permission_requested, id, request}, _context) do
    {:ok, client, message} =
      ACP2.answer_permission(step.link.client, id, permission(request.options))

    send_message(step, client, message)
  end

  defp null_character?(text) when is_binary(text), do: String.contains?(text, <<0>>)
  defp null_character?(list) when is_list(list), do: Enum.any?(list, &null_character?/1)

  defp null_character?(map) when is_map(map),
    do: Enum.any?(map, fn {key, value} -> null_character?(key) or null_character?(value) end)

  defp null_character?(_scalar), do: false

  defp permission(options) do
    option =
      Enum.find(options, &(&1.kind == :allow_once)) ||
        Enum.find(options, &(&1.kind == :allow_always))

    if option, do: {:selected, option.option_id}, else: :cancelled
  end

  defp open_session(%{link: %{generation: generation, session_id: id}} = step, _context)
       when generation > 0 and is_binary(id) do
    params = %ResumeSessionRequest{session_id: id, cwd: @cwd, mcp_servers: [mcp_server()]}

    opened(step, ACP2.resume_session(step.link.client, params))
  end

  defp open_session(step, context) do
    params = %NewSessionRequest{cwd: @cwd, mcp_servers: [mcp_server()]}
    system_prompt = %SystemPrompt{content: [%TextContent{text: context.system}]}
    step = put(step, reported_nano: 0)

    case ACP2.new_session(step.link.client, %{params | system_prompt: system_prompt}) do
      {:error, {:unsupported, :system_prompt}} ->
        step
        |> put(system_in_prompt: true)
        |> opened(ACP2.new_session(step.link.client, params))

      result ->
        opened(step, result)
    end
  end

  defp mcp_server, do: %McpServer{name: @server, server_id: @server}

  defp opened(step, {:ok, client, message}), do: send_message(step, client, message)
  defp opened(step, {:error, {:unsupported, :mcp_over_acp}}), do: fail(step, :mcp_unsupported)

  defp opened(step, {:error, {:unsupported, :session}}),
    do: unsupported(step, "The agent offers no sessions.")

  defp settings(%{settings: settings}) do
    settings
    |> Enum.reject(&match?({_name, nil}, &1))
    |> Enum.sort_by(fn {name, _value} -> {name != "model", name} end)
  end

  defp configure(step, [{name, value} | rest]) do
    case ACP2.set_config_option(step.link.client, name, value) do
      :already_set ->
        configure(step, rest)

      {:ok, client, message} ->
        send_message(step, client, message)

      {:error, {:unknown_option, names}} ->
        unsupported(step, "The agent has no setting #{inspect(name)}. #{offers(names)}")

      {:error, {:not_offered, values}} ->
        unsupported(
          step,
          "The agent does not offer #{inspect(value)} for the setting #{inspect(name)}. #{offers(values)}"
        )
    end
  end

  defp configure(step, []), do: step |> put(ready: true) |> effect(:ready)

  defp offers([]), do: "It offers none."
  defp offers(offered), do: "It offers #{Enum.map_join(offered, ", ", &inspect/1)}."

  defp answer_tool(step, id, reply) do
    {:ok, client, message} = ACP2.answer_mcp(step.link.client, id, reply)
    line = JSONRPC.encode(message)

    if byte_size(line) > @max_line,
      do: answer_tool(step, id, {:error, -32_603, "The tool result is too large to send"}),
      else: step |> put(client: client) |> queue(line)
  end

  defp tool_key(link, id), do: "#{link.generation}:#{id}"

  defp unsupported(step, message), do: fail(step, {:unsupported, message})
  defp fail(step, reason), do: effect(step, {:failed, reason})

  defp send_message(step, client, message),
    do: step |> put(client: client) |> queue(JSONRPC.encode(message))

  defp queue(step, line), do: %{step | out: [line | step.out]}
  defp effect(step, effect), do: %{step | effects: [effect | step.effects]}
  defp put(step, changes), do: %{step | link: struct(step.link, changes)}

  defp number(%Step{link: link, out: out, effects: effects}) do
    {link, numbered} = MessageNumbers.number(link, Enum.reverse(out))
    %Step{link: link, out: numbered, effects: Enum.reverse(effects)}
  end
end

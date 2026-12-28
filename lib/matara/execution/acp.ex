defmodule Matara.Execution.Acp do
  @moduledoc "The ACP link to a Harness as pure functions: a stored link and a message in, a link, messages to send and effects out."

  alias ACP2.Client
  alias ACP2.Implementation
  alias ACP2.McpServer
  alias ACP2.NewSessionRequest
  alias ACP2.ResumeSessionRequest
  alias ACP2.SystemPrompt
  alias ACP2.TextContent
  alias Matara.Execution.AcpLink
  alias Matara.Execution.Events.MessageWritten
  alias Matara.Execution.Events.SessionIdle
  alias Matara.Execution.Events.SessionResumed
  alias Matara.Execution.Events.SessionRunning
  alias Matara.Execution.Events.SessionStarted
  alias Matara.Execution.MessageNumbers

  defmodule Step do
    @moduledoc false
    @enforce_keys [:link]
    defstruct [:link, out: [], effects: []]
  end

  @cwd "/workspace"
  @server "matara"
  @max_line 7_900_000
  @null_character "The arguments hold a null character, which cannot be stored."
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

  def start_session(%AcpLink{client: %Client{phase: :initialized}} = link, context),
    do: {:ok, %Step{link: link} |> open_session(context) |> number()}

  def start_session(%AcpLink{}, _context), do: {:error, :not_ready}

  def prompt(%AcpLink{} = link, text, instructions) do
    if free?(link) do
      {:ok, client, message} =
        ACP2.prompt(link.client, with_instructions(link, text, instructions))

      link = nothing_written(%{link | turns: link.turns + 1, prompting: true})

      {:ok,
       %Step{link: link}
       |> send_message(client, message)
       |> effect(:running)
       |> number()}
    else
      {:error, :busy}
    end
  end

  defp with_instructions(%{turns: 0, system_in_prompt: true}, text, instructions),
    do: instructions <> "\n\n" <> text

  defp with_instructions(_link, text, _instructions), do: text

  def events(%Step{link: link, effects: effects}, now) do
    for effect <- effects,
        event = event(effect, link),
        do: %{event | harness_id: link.harness_id, at: now}
  end

  defp event({:ready, :new}, link), do: %SessionStarted{work_item_id: link.work_item_id}
  defp event({:ready, :resumed}, _link), do: %SessionResumed{}
  defp event(:running, _link), do: %SessionRunning{}
  defp event({:text, text}, _link), do: %MessageWritten{text: text}
  defp event({:idle, :ok, text}, _link), do: %SessionIdle{outcome: :done, text: text}

  defp event({:idle, {:failed, cause}, text}, _link),
    do: %SessionIdle{outcome: :failed, error: inspect(cause), text: text}

  defp event(_effect, _link), do: nil

  def interruption(%AcpLink{client: %Client{state: state}} = link, now)
      when link.prompting or state != :idle do
    [
      %SessionIdle{
        harness_id: link.harness_id,
        outcome: :interrupted,
        text: text(link),
        at: now
      }
    ]
  end

  def interruption(_link, _now), do: []

  def initialized?(%AcpLink{client: %Client{phase: :initialized}}), do: true
  def initialized?(_link), do: false

  def session?(%AcpLink{session_id: id}), do: is_binary(id)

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

  def restarted(%AcpLink{} = link, stops) do
    %{
      link
      | client: nil,
        ready: false,
        prompting: false,
        sent: 0,
        received: 0,
        stops: stops,
        generation: link.generation + 1,
        written: [],
        tool_call_ids: []
    }
  end

  def replaced(%AcpLink{} = link, harness_id) do
    %{
      restarted(link, link.stops)
      | harness_id: harness_id,
        session_id: nil,
        session_started: false,
        system_in_prompt: false,
        turns: 0,
        reported_nano: 0
    }
  end

  def restart_allowed(%AcpLink{} = link, now) do
    stops = Enum.filter(link.stops, &(now - &1 < @stop_window))
    if length(stops) >= @max_stops, do: {:error, :too_many_stops}, else: {:ok, stops}
  end

  defp free?(%{ready: true, prompting: false, client: %Client{state: :idle}}), do: true
  defp free?(_link), do: false

  defp state_changed(%{link: %{prompting: true}} = step, _previous, %{state: :idle} = update),
    do: stopped(step, outcome(update))

  defp state_changed(%{link: %{prompting: false}} = step, :idle, _update),
    do: step |> update_link(&nothing_written/1) |> effect(:running)

  defp state_changed(%{link: %{prompting: false}} = step, _previous, %{state: :idle}),
    do: stopped(step, :ok)

  defp state_changed(step, _previous, _update), do: step

  defp outcome(%{stop_reason: :end_turn}), do: :ok

  defp outcome(%{error: %{code: code, message: message}}), do: {:failed, {:rpc, code, message}}

  defp outcome(%{stop_reason: reason}), do: {:failed, {:incomplete, reason}}

  defp stopped(step, outcome) do
    step
    |> effect({:idle, outcome, text(step.link)})
    |> put(prompting: false)
    |> update_link(&nothing_written/1)
  end

  defp nothing_written(link), do: %{link | written: [], tool_call_ids: []}

  defp text(%{written: written}) do
    case for(%{"text" => text} <- written, text != "", do: text) do
      [] -> nil
      texts -> Enum.join(texts, "\n\n")
    end
  end

  defp storable(text), do: String.replace(text, <<0>>, "")

  defp put_text(link, message_id, change) do
    if Enum.any?(link.written, &(&1["message_id"] == message_id)) do
      written =
        for message <- link.written do
          if message["message_id"] == message_id,
            do: Map.update!(message, "text", change),
            else: message
        end

      %{link | written: written}
    else
      %{link | written: link.written ++ [%{"message_id" => message_id, "text" => change.("")}]}
    end
  end

  defp tool_requested(step, %{method: "tools/call"}), do: called_a_tool(step)
  defp tool_requested(step, _request), do: step

  defp called_a_tool(step) do
    step = if text = text(step.link), do: effect(step, {:text, text}), else: step
    put(step, written: [])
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
          "The Harness did not confirm #{inspect(value)} for the setting #{inspect(name)}."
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
           "The Harness speaks ACP version #{version}, and Matara speaks version 2."
         )

  defp handle_effect(step, {:request_failed, :resume_session, _error}, _context),
    do: effect(step, :resume_refused)

  defp handle_effect(step, {:request_failed, method, %JSONRPC.Error{} = error}, _context),
    do: fail(step, {:rpc, method, error.code, error.message})

  defp handle_effect(step, {:request_failed, method, _invalid}, _context),
    do: fail(step, {:rpc, method, :invalid})

  defp handle_effect(step, {:prompt_inserted, _id, _message_id}, _context), do: step

  defp handle_effect(step, {:prompt_rejected, _id, error}, _context),
    do: stopped(step, {:failed, {:rpc, error.code, error.message}})

  defp handle_effect(step, {:cost_reported, cost}, _context), do: effect(step, {:cost, cost})

  defp handle_effect(step, {:text_added, message_id, text}, _context),
    do: update_link(step, &put_text(&1, message_id, fn written -> written <> storable(text) end))

  defp handle_effect(step, {:text_replaced, message_id, text}, _context),
    do: update_link(step, &put_text(&1, message_id, fn _written -> storable(text) end))

  defp handle_effect(%{link: link} = step, {:tool_called, id}, _context) do
    if id in link.tool_call_ids,
      do: step,
      else: step |> called_a_tool() |> put(tool_call_ids: [id | link.tool_call_ids])
  end

  defp handle_effect(step, {:mcp_requested, id, request}, _context) do
    if null_character?(request.params),
      do: answer_tool(step, id, {:error, -32_602, @null_character}),
      else:
        step
        |> tool_requested(request)
        |> effect({:tool_request, tool_key(step.link, id), request})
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

  defp open_session(step, %{instructions: nil}) do
    case ACP2.new_session(step.link.client, new_session()) do
      {:ok, _client, _message} -> effect(step, :initialized)
      unsupported -> opened(step, unsupported)
    end
  end

  defp open_session(step, context) do
    params = new_session()
    system_prompt = %SystemPrompt{content: [%TextContent{text: context.instructions}]}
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

  defp new_session, do: %NewSessionRequest{cwd: @cwd, mcp_servers: [mcp_server()]}
  defp mcp_server, do: %McpServer{name: @server, server_id: @server}

  defp opened(step, {:ok, client, message}), do: send_message(step, client, message)
  defp opened(step, {:error, {:unsupported, :mcp_over_acp}}), do: fail(step, :mcp_unsupported)

  defp opened(step, {:error, {:unsupported, :session}}),
    do: unsupported(step, "The Harness offers no sessions.")

  defp settings(%{settings: settings}) do
    settings
    |> Map.delete("inference")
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
        unsupported(step, "The Harness has no setting #{inspect(name)}. #{offers(names)}")

      {:error, {:not_offered, values}} ->
        unsupported(
          step,
          "The Harness does not offer #{inspect(value)} for the setting #{inspect(name)}. #{offers(values)}"
        )
    end
  end

  defp configure(%{link: %{session_started: started}} = step, []) do
    step
    |> put(ready: true, session_started: true)
    |> effect({:ready, if(started, do: :resumed, else: :new)})
  end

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
  defp update_link(step, change), do: %{step | link: change.(step.link)}
  defp put(step, changes), do: %{step | link: struct(step.link, changes)}

  defp number(%Step{link: link, out: out, effects: effects}) do
    {link, numbered} = MessageNumbers.number(link, Enum.reverse(out))
    %Step{link: link, out: numbered, effects: Enum.reverse(effects)}
  end
end

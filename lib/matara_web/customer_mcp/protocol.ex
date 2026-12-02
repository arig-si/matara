defmodule MataraWeb.CustomerMcp.Protocol do
  @moduledoc false

  require Logger

  alias Matara.CustomerMcp.Tasks
  alias MataraWeb.CustomerMcp.{InputResponses, Numbers, Result}
  alias MataraWeb.Mcp.CustomerTools

  # These modules are delivered on sibling branches.
  @compile {:no_warn_undefined, [CustomerTools, Tasks]}

  @version "2026-07-28"
  @version_key "io.modelcontextprotocol/protocolVersion"
  @capabilities_key "io.modelcontextprotocol/clientCapabilities"
  @client_info_key "io.modelcontextprotocol/clientInfo"
  @log_level_key "io.modelcontextprotocol/logLevel"
  @extension "io.modelcontextprotocol/tasks"
  @extension_capabilities %{"extensions" => %{@extension => %{}}}
  @private_cache %{"cacheScope" => "private", "ttlMs" => 0}
  @wait "wait_on_work_order"
  @task_methods ~w(tasks/get tasks/update tasks/cancel)
  @name_source Map.merge(
                 %{"tools/call" => "name", "resources/read" => "uri", "prompts/get" => "name"},
                 Map.new(@task_methods, &{&1, "taskId"})
               )
  @capability_children %{"elicitation" => ~w(form url), "sampling" => ~w(context tools)}
  @log_levels ~w(debug info notice warning error critical alert emergency)

  def handle(body, headers, scope) do
    case decode(body) do
      {:ok, message} -> request(message, headers, scope)
      :error -> error(:absent, 400, -32700, "Parse error")
    end
  end

  defp decode(body) do
    case JSON.decode(body, nil,
           float: &decimal_token/1,
           object_start: fn _ -> %{} end,
           object_push: &unique_key/3,
           object_finish: fn object, outer -> {object, outer} end
         ) do
      {message, nil, ""} -> {:ok, message}
      _ -> :error
    end
  catch
    :duplicate_customer_mcp_json_key -> :error
  end

  defp unique_key(key, _value, object) when is_map_key(object, key),
    do: throw(:duplicate_customer_mcp_json_key)

  defp unique_key(key, value, object), do: Map.put(object, key, value)

  # Match the Runner's exact-decimal representation, including OTP's exponent normalization.
  defp decimal_token(token),
    do: {:json_decimal, Regex.replace(~r/^(-?\d+)\.0(e[+-]?\d+)$/i, token, "\\1\\2")}

  defp request(%{"jsonrpc" => "2.0", "method" => method} = message, headers, scope)
       when is_binary(method) and not is_map_key(message, "result") and
              not is_map_key(message, "error") do
    case Map.fetch(message, "id") do
      {:ok, candidate} ->
        case Numbers.request_id(candidate) do
          {:ok, id} -> admit(id, method, Map.get(message, "params"), headers, scope)
          :error -> invalid_request(nil)
        end

      :error ->
        if String.starts_with?(method, "notifications/"),
          do: {400, nil},
          else: invalid_request(message)
    end
  end

  defp request(message, _headers, _scope), do: invalid_request(message)

  defp invalid_request(%{"id" => candidate}) do
    case Numbers.request_id(candidate) do
      {:ok, id} -> error(id, 400, -32600, "Invalid request")
      :error -> invalid_request(nil)
    end
  end

  defp invalid_request(_message), do: error(:absent, 400, -32600, "Invalid request")

  defp admit(id, method, params, headers, scope) do
    outcome =
      with {:ok, version, capabilities} <- metadata(params),
           {:ok, mirrors} <- mirrors(version, method, params),
           :ok <- compare_mirrors(mirrors, headers),
           :ok <- supported_version(version),
           :ok <- require_extension(method, params, capabilities),
           :ok <- reject_request_state(params) do
        dispatch(method, params, scope)
      end

    respond(id, outcome)
  rescue
    exception ->
      Logger.error("Customer MCP RPC failed (#{inspect(exception.__struct__)})")
      respond(id, {:error, :internal})
  end

  defp metadata(%{"_meta" => %{@version_key => version, @capabilities_key => caps} = meta})
       when is_binary(version) and is_map(caps) do
    if client_info?(meta) and
         Map.get(meta, @log_level_key, "info") in @log_levels and
         valid_progress_token?(meta) and client_capabilities?(caps),
       do: {:ok, version, caps},
       else: {:error, :invalid_params}
  end

  defp metadata(_params), do: {:error, :metadata_required}

  defp client_info?(meta) when not is_map_key(meta, @client_info_key), do: true

  defp client_info?(%{@client_info_key => %{"name" => name, "version" => version} = info})
       when is_binary(name) and is_binary(version) do
    Enum.all?(~w(description title websiteUrl), &is_binary(Map.get(info, &1, ""))) and
      InputResponses.icons?(Map.get(info, "icons", []))
  end

  defp client_info?(_meta), do: false

  defp valid_progress_token?(meta) do
    match?({:ok, _}, Numbers.request_id(Map.get(meta, "progressToken", "")))
  end

  defp client_capabilities?(caps) do
    Enum.all?(~w(elicitation sampling roots extensions experimental), fn key ->
      value = Map.get(caps, key, %{})
      is_map(value) and capability_settings?(key, value)
    end)
  end

  defp capability_settings?(key, value) when key in ["extensions", "experimental"],
    do: Enum.all?(value, fn {_name, settings} -> is_map(settings) end)

  defp capability_settings?(key, value),
    do: Enum.all?(Map.get(@capability_children, key, []), &is_map(Map.get(value, &1, %{})))

  defp mirrors(version, method, params) do
    required = [{"mcp-protocol-version", version}, {"mcp-method", method}]

    case Map.fetch(@name_source, method) do
      {:ok, key} ->
        case params do
          %{^key => value} when is_binary(value) -> {:ok, [{"mcp-name", value} | required]}
          _ when method in @task_methods -> {:error, :unknown_task}
          _ -> {:error, :invalid_params}
        end

      :error ->
        {:ok, required}
    end
  end

  defp compare_mirrors(mirrors, headers) do
    if Enum.all?(mirrors, &matching_header?(&1, headers)),
      do: :ok,
      else: {:error, :header_mismatch}
  end

  defp matching_header?({key, expected}, headers) do
    case for({header, value} <- headers, String.downcase(header, :ascii) == key, do: value) do
      [actual] -> decode_header(actual) == {:ok, expected}
      _ -> false
    end
  end

  defp decode_header("=?base64?" <> encoded = value) do
    if String.ends_with?(encoded, "?=") do
      encoded = binary_part(encoded, 0, byte_size(encoded) - 2)

      with {:ok, decoded} <- Base.decode64(encoded),
           true <- Base.encode64(decoded) == encoded and String.valid?(decoded) do
        {:ok, decoded}
      else
        _ -> :error
      end
    else
      plain_header(value)
    end
  end

  defp decode_header(value), do: plain_header(value)

  defp plain_header(value) do
    if Regex.match?(~r/\A[\x20-\x7e\t]*\z/, value) and String.trim(value) == value,
      do: {:ok, value},
      else: :error
  end

  defp supported_version(@version), do: :ok
  defp supported_version(version), do: {:error, {:unsupported_version, version}}

  defp require_extension(method, params, caps) do
    if extension_required?(method, params) and
         not is_map(get_in(caps, ["extensions", @extension])),
       do: {:error, :missing_capability},
       else: :ok
  end

  defp extension_required?(method, _params) when method in @task_methods, do: true
  defp extension_required?("tools/call", %{"name" => @wait}), do: true

  defp extension_required?("subscriptions/listen", %{"notifications" => %{"taskIds" => _}}),
    do: true

  defp extension_required?(_method, _params), do: false

  defp reject_request_state(%{"requestState" => _}), do: {:error, :invalid_params}
  defp reject_request_state(_params), do: :ok

  defp dispatch("server/discover", _params, _scope) do
    @private_cache
    |> Map.put("supportedVersions", [@version])
    |> Map.put("capabilities", Map.put(@extension_capabilities, "tools", %{}))
    |> complete()
  end

  defp dispatch("tools/list", %{"cursor" => _}, _scope), do: {:error, :invalid_params}

  defp dispatch("tools/list", _params, _scope),
    do: complete(Map.put(@private_cache, "tools", tools()))

  defp dispatch("tools/call", %{"name" => name} = params, scope) do
    arguments = Map.get(params, "arguments", %{})

    with :ok <- Tasks.rate_limit(scope, :tool),
         true <- is_map(arguments),
         true <- InputResponses.valid?(Map.get(params, "inputResponses", %{})) do
      call_tool(scope, name, arguments)
    else
      false -> {:error, :invalid_params}
      error -> error
    end
  end

  defp dispatch("tasks/update", %{"taskId" => id} = params, scope) do
    responses = Map.get(params, "inputResponses")

    with true <- InputResponses.valid?(responses),
         :ok <- Tasks.rate_limit(scope, :task) do
      Tasks.update(scope, id, responses)
    else
      false -> {:error, :invalid_params}
      error -> error
    end
  end

  defp dispatch(method, %{"taskId" => id}, scope) when method in ["tasks/get", "tasks/cancel"] do
    with :ok <- Tasks.rate_limit(scope, :task) do
      case method do
        "tasks/get" -> Tasks.get(scope, id)
        "tasks/cancel" -> Tasks.cancel(scope, id)
      end
    end
  end

  defp dispatch(_method, _params, _scope), do: {:error, :method_not_found}

  defp tools, do: Enum.sort_by(CustomerTools.definitions(), & &1.name)

  defp call_tool(scope, @wait, arguments), do: Tasks.start(scope, arguments)

  defp call_tool(scope, name, arguments) do
    if Enum.any?(CustomerTools.definitions(), &(&1.name == name)) do
      case CustomerTools.call(scope, name, arguments) do
        {:ok, payload} -> {:ok, Result.tool(payload)}
        {:error, :unauthenticated} -> {:error, :unauthorized}
        {:error, reason} -> {:error, {:tool, reason}}
      end
    else
      {:error, :unknown_tool}
    end
  end

  defp complete(fields), do: {:ok, Result.complete(fields)}

  defp respond(id, {:ok, result}),
    do: {200, Map.put(envelope(id), "result", Result.with_server_info(result))}

  defp respond(id, {:error, {:rate_limited, seconds}}) do
    {429, response} = error(id, 429, 429, "Request limit reached")
    {429, response, seconds}
  end

  defp respond(_id, {:error, :unauthorized}), do: {401, nil}

  defp respond(id, {:error, {:tool, reason}})
       when reason in [:forbidden, :not_found, :conflict] or
              is_struct(reason, Ecto.Changeset) or
              (is_tuple(reason) and tuple_size(reason) == 2 and elem(reason, 0) == :rule and
                 is_binary(elem(reason, 1))) do
    respond(id, {:ok, Result.tool_error(reason)})
  end

  defp respond(id, {:error, :metadata_required}),
    do: error(id, 400, -32602, "Request metadata is required for MCP #{@version}")

  defp respond(id, {:error, :invalid_params}), do: error(id, 400, -32602, "Invalid params")
  defp respond(id, {:error, :unknown_task}), do: error(id, 400, -32602, "Unknown task")
  defp respond(id, {:error, :unknown_tool}), do: error(id, 400, -32602, "Unknown tool")
  defp respond(id, {:error, :header_mismatch}), do: error(id, 400, -32020, "Header mismatch")
  defp respond(id, {:error, :method_not_found}), do: error(id, 404, -32601, "Method not found")

  defp respond(id, {:error, :missing_capability}) do
    error(id, 400, -32021, "Missing required client capability", %{
      "requiredCapabilities" => @extension_capabilities
    })
  end

  defp respond(id, {:error, {:unsupported_version, version}}) do
    error(id, 400, -32022, "Unsupported protocol version", %{
      "supported" => [@version],
      "requested" => version
    })
  end

  defp respond(id, {:error, _reason}),
    do: {500, Map.put(envelope(id), "error", Result.internal_error())}

  defp error(id, status, code, message, data \\ nil) do
    error = %{"code" => code, "message" => message}
    error = if data, do: Map.put(error, "data", data), else: error
    {status, Map.put(envelope(id), "error", error)}
  end

  defp envelope(:absent), do: %{"jsonrpc" => "2.0"}
  defp envelope(id), do: %{"jsonrpc" => "2.0", "id" => id}
end

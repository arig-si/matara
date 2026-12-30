defmodule Matara.Extensions.Connections.ManagerTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureLog

  alias JSONRPC.Error
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias Matara.Extensions.Announcement
  alias Matara.Extensions.Client
  alias Matara.Extensions.Extension
  alias MataraWeb.ExtensionAPI.Endpoint
  alias MataraWeb.ScriptedExtension

  @identifier "com.example.clone"
  @unavailable "Extension #{@identifier} is unavailable"
  @timings [first_retry: 20, max_retry: 40, ping: 20, silence: 2_000, initialize: 500]
  @slow_retries [first_retry: 150, max_retry: 1_000]
  @unread "The registered Extensions could not be read"

  defmodule Echo do
    @moduledoc false
    @behaviour MataraWeb.ExtensionAPI.RequestHandler

    @impl true
    def methods, do: ~w(echo/say echo/refuse echo/crash)

    @impl true
    def handle_request(identifier, "echo/say", params),
      do: {:ok, %{from: identifier, params: params}}

    def handle_request(_identifier, "echo/refuse", _params), do: {:error, -32_012, "Not now"}
    def handle_request(_identifier, "echo/crash", _params), do: raise("boom")
  end

  setup do
    %{
      url: ScriptedExtension.start!(),
      owner: Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    }
  end

  defp start_connection_manager(options \\ []) do
    connection_manager = :"extensions_#{System.unique_integer([:positive])}"
    Extensions.subscribe_to_faults(connection_manager)

    options =
      Keyword.merge([name: connection_manager, callers: [self()], timings: @timings], options)

    start_supervised!({Endpoint, options})
    connection_manager
  end

  defp with_connection_manager(ctx, options \\ []) do
    connection_manager = start_connection_manager(options)
    assert_faults([])
    Map.put(ctx, :connection_manager, connection_manager)
  end

  defp healthy(ctx, result \\ %{}, identifier \\ @identifier) do
    {socket, request} = connect(identifier)
    assert_faults(["Extension #{identifier} is unavailable"])
    ScriptedExtension.answer_initialize(socket, request, result)
    assert_faults([])
    Map.put(ctx, :socket, socket)
  end

  defp connection(connection_manager, identifier) do
    [{pid, _status}] =
      Registry.select(Module.concat(connection_manager, Registry), [
        {{{identifier, :_}, :"$1", :"$2"}, [], [{{:"$1", :"$2"}}]}
      ])

    pid
  end

  defp upgraded_at do
    assert_receive {:extension_upgrade, _path, _authorization}, 2_000
    System.monotonic_time(:millisecond)
  end

  defp register(ctx, identifier \\ @identifier) do
    {:ok, %{key: key}} =
      Extensions.register(ctx.owner, identifier, %{
        "title" => identifier,
        "websocket_url" => ctx.url
      })

    key
  end

  defp connect(identifier \\ @identifier) do
    assert_receive {:from_matara, socket,
                    %{
                      "method" => "initialize",
                      "params" => %{"extension" => %{"identifier" => ^identifier}}
                    } = request},
                   2_000

    {socket, request}
  end

  defp assert_faults(expected), do: assert_receive({:extension_faults, ^expected}, 2_000)

  test "dials with the key, initializes and is healthy", ctx do
    ctx = with_connection_manager(ctx)
    assert Extensions.healthy?(ctx.connection_manager)
    key = register(ctx)

    assert_receive {:extension_upgrade, "/matara", ["Bearer " <> ^key]}, 2_000
    {socket, request} = connect()

    assert %{"jsonrpc" => "2.0", "params" => %{"protocolVersion" => 1}} = request
    assert_faults([@unavailable])
    refute Extensions.healthy?(ctx.connection_manager)

    ScriptedExtension.answer_initialize(socket, request, %{
      "hooks" => ["workbench/prepare"],
      "events" => ["workbench/destroyed"]
    })

    assert_faults([])
    assert Extensions.healthy?(ctx.connection_manager)

    assert Extensions.connected(ctx.connection_manager) == [
             %Announcement{
               identifier: @identifier,
               hooks: ["workbench/prepare"],
               events: ["workbench/destroyed"],
               depends_on: [],
               ui: %Announcement.Ui{settings: nil},
               routes: [],
               media_models: false,
               web_providers: false,
               decision_providers: false,
               tools: false
             }
           ]
  end

  test "keeps the Settings path an Extension announces", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)

    healthy(ctx, %{"ui" => %{"settings" => "/settings"}})

    assert [%{ui: %{settings: "/settings"}}] =
             Extensions.connected(ctx.connection_manager)
  end

  test "names the connected Extensions that offer media models", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    assert Extensions.media_model_extensions(ctx.connection_manager) == []

    healthy(ctx, %{"mediaModels" => true})

    assert [%{identifier: @identifier}] =
             Extensions.media_model_extensions(ctx.connection_manager)
  end

  test "names the connected Extensions that offer web providers", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    assert Extensions.web_provider_extensions(ctx.connection_manager) == []

    healthy(ctx, %{"webProviders" => true})

    assert Extensions.web_provider_extensions(ctx.connection_manager) == [@identifier]
  end

  test "names the connected Extensions that offer decision providers", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    assert Extensions.decision_provider_extensions(ctx.connection_manager) == []

    healthy(ctx, %{"decisionProviders" => true})

    assert Extensions.decision_provider_extensions(ctx.connection_manager) == [@identifier]
  end

  test "names the connected Extensions that bring tools, with their handles", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    assert Extensions.tool_extensions(ctx.connection_manager) == []

    healthy(ctx, %{"tools" => true})

    assert [%{identifier: @identifier, handle: handle}] =
             Extensions.tool_extensions(ctx.connection_manager)

    assert handle == Extensions.get_extension!(ctx.owner, @identifier).handle
  end

  test "closes a connection whose announcement does not fit", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)

    capture_log(fn ->
      for result <- [
            %{"ui" => "/x"},
            %{"ui" => %{"settings" => 1}},
            %{"routes" => [%{"public" => true}]},
            %{"routes" => [%{"path" => "return"}]},
            %{"routes" => [%{"path" => "/*/return"}]},
            %{"mediaModels" => "yes"},
            %{"webProviders" => "yes"},
            %{"decisionProviders" => "yes"},
            %{"tools" => "yes"}
          ] do
        {socket, request} = connect()
        ScriptedExtension.answer_initialize(socket, request, result)
        assert_receive {:extension_closed, ^socket}, 2_000
      end
    end)
  end

  test "sends a request and gives its result or error", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    %{socket: socket} = healthy(ctx)

    task =
      Task.async(fn ->
        Client.request(@identifier, "x/y", %{a: 1}, 2_000, ctx.connection_manager)
      end)

    assert_receive {:from_matara, ^socket,
                    %{"method" => "x/y", "id" => id, "params" => %{"a" => 1}}}

    ScriptedExtension.push(socket, %{"jsonrpc" => "2.0", "id" => id, "result" => %{"b" => 2}})
    assert Task.await(task) == {:ok, %{"b" => 2}}

    task =
      Task.async(fn ->
        Client.request(@identifier, "x/y", %{}, 2_000, ctx.connection_manager)
      end)

    assert_receive {:from_matara, ^socket, %{"method" => "x/y", "id" => id}}

    ScriptedExtension.push(socket, %{
      "jsonrpc" => "2.0",
      "id" => id,
      "error" => %{"code" => -1, "message" => "no"}
    })

    assert {:error, %Error{code: -1, message: "no"}} = Task.await(task)

    assert Client.request(@identifier, "x/y", %{}, 20, ctx.connection_manager) ==
             {:error, :timeout}

    assert Client.request("com.example.none", "x/y", %{}, 20, ctx.connection_manager) ==
             {:error, :not_connected}

    ScriptedExtension.push(socket, %{"jsonrpc" => "2.0", "id" => 9, "method" => "x/z"})
    assert_receive {:from_matara, ^socket, %{"id" => 9, "error" => %{"code" => -32_601}}}
  end

  test "connects again after a lost connection", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    %{socket: socket} = healthy(ctx)

    log =
      capture_log(fn ->
        ScriptedExtension.disconnect(socket)
        assert_faults([@unavailable])
      end)

    assert log =~ @unavailable

    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request)
    assert_faults([])
  end

  test "names the unknown names an Extension asks for", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    {socket, request} = connect()

    capture_log(fn ->
      assert_faults([@unavailable])

      ScriptedExtension.answer_initialize(socket, request, %{
        "hooks" => ["workbench/polish"],
        "events" => ["workbench/painted"],
        "dependsOn" => ["si.arig.matara.gitlab"]
      })

      assert_faults([
        "Extension #{@identifier} asks for an unknown Extension Hook: workbench/polish",
        "Extension #{@identifier} asks for an unknown Extension Event: workbench/painted",
        "Extension #{@identifier} depends on si.arig.matara.gitlab, which is not registered"
      ])
    end)
  end

  test "closes the connection of a replaced or deleted registration", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request)

    key = register(ctx)
    assert_receive {:extension_closed, ^socket}, 2_000
    assert_receive {:extension_upgrade, _path, ["Bearer " <> ^key]}, 2_000
    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request)

    extension = Extensions.get_extension!(ctx.owner, @identifier)
    {:ok, _} = Extensions.delete_extension(ctx.owner, extension)
    assert_receive {:extension_closed, ^socket}, 2_000
    :sys.get_state(ctx.connection_manager)
    assert Extensions.connected(ctx.connection_manager) == []
  end

  test "an Extension that cannot be reached is unavailable", ctx do
    ctx = with_connection_manager(ctx)
    identifier = "com.example.unreached"
    text = "Extension #{identifier} is unavailable"

    log =
      capture_log(fn ->
        register(%{ctx | url: "ws://127.0.0.1:1"}, identifier)
        assert_faults([text])
        Process.sleep(100)
      end)

    assert length(String.split(log, text)) == 2
  end

  test "connects to the registered Extensions when it starts", ctx do
    register(ctx)
    connection_manager = start_connection_manager()

    ctx = healthy(Map.put(ctx, :connection_manager, connection_manager))
    assert [%{identifier: @identifier}] = Extensions.connected(ctx.connection_manager)
  end

  test "retries at once, also on 401", ctx do
    url = ScriptedExtension.start!(status: 401)
    ctx = with_connection_manager(ctx, timings: [first_retry: 60_000, max_retry: 60_000])

    capture_log(fn ->
      register(%{ctx | url: url})
      assert_faults([@unavailable])
      for _ <- 1..2, do: upgraded_at()
    end)

    refute Extensions.healthy?(ctx.connection_manager)
  end

  test "waits twice as long each time, also on 401", ctx do
    url = ScriptedExtension.start!(status: 401)
    ctx = with_connection_manager(ctx, timings: @slow_retries)

    capture_log(fn ->
      started = System.monotonic_time(:millisecond)
      register(%{ctx | url: url})
      assert_faults([@unavailable])
      [_, _, third, fourth] = for _ <- 1..4, do: upgraded_at()

      assert third - started >= 140
      assert fourth - started >= 440
    end)

    refute Extensions.healthy?(ctx.connection_manager)
  end

  test "keeps backing off while an Extension answers initialize and drops", ctx do
    ctx = with_connection_manager(ctx, timings: @slow_retries)
    register(ctx)

    capture_log(fn ->
      [_, second, third, fourth] =
        for _ <- 1..4 do
          at = upgraded_at()
          ScriptedExtension.disconnect(healthy(ctx).socket)
          at
        end

      assert third - second >= 140
      assert fourth - third >= 290
    end)
  end

  test "starts the waits over once a connection has stayed up", ctx do
    ctx =
      with_connection_manager(ctx, timings: [stable: 50, first_retry: 60_000, max_retry: 60_000])

    register(ctx)

    capture_log(fn ->
      for _ <- 1..3, reduce: ctx do
        ctx ->
          ctx = healthy(ctx)
          connection = connection(ctx.connection_manager, @identifier)
          wait_until(fn -> :sys.get_state(connection).retries == 0 end)
          drain_upgrades()
          ScriptedExtension.disconnect(ctx.socket)
          upgraded_at()
          ctx
      end
    end)
  end

  test "tells when an Extension connects, answers and cannot be reached", ctx do
    ctx = with_connection_manager(ctx)
    Extensions.subscribe_to_statuses(ctx.connection_manager)
    register(ctx)
    assert_receive {:extension_statuses, %{@identifier => :connecting}}, 2_000

    ctx = healthy(ctx)
    assert_receive {:extension_statuses, %{@identifier => {:up, %Announcement{}}}}, 2_000

    set_enabled(ctx, false)
    assert_receive {:extension_statuses, statuses} when statuses == %{}, 2_000

    capture_log(fn ->
      register(%{ctx | url: "ws://127.0.0.1:1"})
      assert_receive {:extension_statuses, %{@identifier => :down}}, 2_000
    end)
  end

  test "closes and retries when initialize is refused", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    {socket, %{"id" => id}} = connect()

    capture_log(fn ->
      ScriptedExtension.push(socket, %{
        "jsonrpc" => "2.0",
        "id" => id,
        "error" => %{"code" => -32_000, "message" => "Unsupported protocol version"}
      })

      assert_receive {:extension_closed, ^socket}, 2_000
      connect()
    end)

    assert_faults([@unavailable])
    refute Extensions.healthy?(ctx.connection_manager)
  end

  test "an Extension registered before the upgrade does not count for health" do
    Repo.insert!(%Extension{
      identifier: @identifier,
      title: "Clone",
      websocket_url: "",
      enabled: false,
      ciphertext: Matara.Encryption.encrypt(String.duplicate("A", 43), "extension-key:v1"),
      registered_at: DateTime.utc_now(:microsecond)
    })

    connection_manager = start_connection_manager()

    assert_faults([])
    assert Extensions.healthy?(connection_manager)
    assert Extensions.connected(connection_manager) == []
    assert Registry.count(Module.concat(connection_manager, Registry)) == 0
  end

  defp set_enabled(ctx, enabled, identifier \\ @identifier) do
    extension = Extensions.get_extension!(ctx.owner, identifier)
    {:ok, _} = Extensions.set_enabled(ctx.owner, extension, %{"enabled" => enabled})
  end

  test "disabling closes the connection and enabling opens one again", ctx do
    ctx = with_connection_manager(ctx)
    key = register(ctx)
    ctx = healthy(ctx)
    socket = ctx.socket

    set_enabled(ctx, false)

    assert_receive {:extension_closed, ^socket}, 2_000
    :sys.get_state(ctx.connection_manager)
    assert Extensions.healthy?(ctx.connection_manager)
    assert Extensions.connected(ctx.connection_manager) == []

    assert Client.request(@identifier, "x/y", %{}, 20, ctx.connection_manager) ==
             {:error, :not_connected}

    assert Client.notify(@identifier, "x/y", %{}, ctx.connection_manager) ==
             {:error, :not_connected}

    set_enabled(ctx, true)

    assert_faults([@unavailable])
    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request)
    assert_faults([])
    assert_received {:extension_upgrade, _path, ["Bearer " <> ^key]}
  end

  test "enabling right after disabling keeps a connection", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    ctx = healthy(ctx)
    socket = ctx.socket
    closing = connection(ctx.connection_manager, @identifier)

    :sys.suspend(closing)
    set_enabled(ctx, false)
    :sys.get_state(ctx.connection_manager)
    set_enabled(ctx, true)
    :sys.get_state(ctx.connection_manager)
    :sys.resume(closing)

    assert_receive {:extension_closed, ^socket}, 2_000
    healthy(ctx)
  end

  test "a dependency on a disabled Extension is a fault", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx, "com.example.other")
    set_enabled(ctx, false, "com.example.other")
    register(ctx)
    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request, %{"dependsOn" => ["com.example.other"]})

    assert_faults([
      "Extension #{@identifier} depends on com.example.other, which is disabled"
    ])
  end

  test "a crashed connection comes back without touching the others", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    ctx = healthy(ctx)
    other = "com.example.other"
    register(ctx, other)
    %{socket: other_socket} = healthy(ctx, %{}, other)
    crashing = connection(ctx.connection_manager, @identifier)
    kept = connection(ctx.connection_manager, other)
    refute inspect(:sys.get_state(crashing), limit: :infinity) =~ "Bearer"

    log =
      capture_log(fn ->
        Process.exit(crashing, :kill)
        healthy(ctx)
      end)

    assert log =~ "The connection with Extension #{@identifier} crashed: :killed"
    assert connection(ctx.connection_manager, other) == kept
    refute_received {:extension_closed, ^other_socket}
  end

  test "keeps the key out of what can be inspected", ctx do
    ctx = with_connection_manager(ctx)
    key = register(ctx)
    ctx = healthy(ctx)

    state = :sys.get_state(connection(ctx.connection_manager, @identifier))
    refute inspect(state, limit: :infinity, printable_limit: :infinity) =~ key

    refute inspect(:sys.get_state(ctx.connection_manager),
             limit: :infinity,
             printable_limit: :infinity
           ) =~ key
  end

  test "a restarted connection manager finds the connections it left", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    ctx = healthy(ctx)
    connection_manager = Process.whereis(ctx.connection_manager)
    kept = connection(ctx.connection_manager, @identifier)

    Process.exit(connection_manager, :kill)
    wait_until(fn -> Process.whereis(ctx.connection_manager) not in [nil, connection_manager] end)
    :sys.get_state(ctx.connection_manager)

    assert Extensions.healthy?(ctx.connection_manager)
    assert connection(ctx.connection_manager, @identifier) == kept
    socket = ctx.socket
    refute_received {:extension_closed, ^socket}
  end

  test "holds the health and reads again when the registrations cannot be read", ctx do
    register(ctx)
    failures = :counters.new(1, [])

    read = fn ->
      :counters.add(failures, 1, 1)
      if :counters.get(failures, 1) < 2, do: raise("no database")
      Extensions.Registrations.connection_targets()
    end

    log =
      capture_log(fn ->
        connection_manager = start_connection_manager(read: read)
        assert Extensions.faults(connection_manager) == [@unread]
        refute Extensions.healthy?(connection_manager)
        assert_receive {:extension_faults, [@unavailable]}, 3_000
      end)

    assert log =~ @unread
    assert log =~ "no database"
  end

  test "without a connection manager the Extensions are not healthy and say why" do
    refute Extensions.healthy?(:extensions_not_started)
    assert Extensions.faults(:extensions_not_started) == [@unread]
  end

  test "hands an Extension's request to the handler of its method", ctx do
    handlers = Map.new(Echo.methods(), &{&1, Echo})
    ctx = with_connection_manager(ctx, handlers: handlers)
    register(ctx)
    %{socket: socket} = healthy(ctx)

    ask = fn id, method ->
      ScriptedExtension.push(socket, %{
        "jsonrpc" => "2.0",
        "id" => id,
        "method" => method,
        "params" => %{"a" => 1}
      })

      assert_receive {:from_matara, ^socket, %{"id" => ^id} = reply}, 2_000
      reply
    end

    assert %{"result" => %{"from" => @identifier, "params" => %{"a" => 1}}} =
             ask.(1, "echo/say")

    assert %{"error" => %{"code" => -32_012, "message" => "Not now"}} = ask.(2, "echo/refuse")

    capture_log(fn ->
      assert %{"error" => %{"code" => -32_603}} = ask.(3, "echo/crash")
    end)

    assert %{"error" => %{"code" => -32_601}} = ask.(4, "echo/unknown")
  end

  test "answers the storage methods over the connection", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    %{socket: socket} = healthy(ctx)
    connection = connection(ctx.connection_manager, @identifier)
    Ecto.Adapters.SQL.Sandbox.allow(Matara.Repo, self(), connection)

    ask = fn id, method, params ->
      ScriptedExtension.push(socket, %{
        "jsonrpc" => "2.0",
        "id" => id,
        "method" => method,
        "params" => params
      })

      assert_receive {:from_matara, ^socket, %{"id" => ^id} = reply}, 2_000
      reply
    end

    set = %{"key" => "app", "value" => %{"a" => nil}, "secret" => true}
    assert %{"result" => %{}} = ask.(1, "storage/set", set)

    assert %{"result" => %{"value" => %{"a" => nil}, "secret" => true}} =
             ask.(2, "storage/get", %{"key" => "app"})

    assert %{"result" => %{}} = ask.(3, "storage/set", %{"key" => "none", "value" => nil})

    assert %{"result" => %{"value" => nil, "secret" => false}} =
             ask.(4, "storage/get", %{"key" => "none"})

    assert %{"result" => nil} = ask.(5, "storage/get", %{"key" => "unset"})

    assert %{"result" => %{"entries" => entries}} = ask.(6, "storage/list", %{"prefix" => ""})
    assert %{"result" => %{"entries" => ^entries}} = ask.(7, "storage/list", %{})

    assert entries == [
             %{"key" => "app", "secret" => true},
             %{"key" => "none", "secret" => false}
           ]

    assert %{"result" => %{}} = ask.(8, "storage/delete", %{"key" => "app"})
    assert %{"result" => nil} = ask.(9, "storage/get", %{"key" => "app"})

    invalid = %{"code" => -32_602, "message" => "Invalid params"}
    data = %{"errors" => %{"key" => ["should be at most 256 byte(s)"]}}
    key = String.duplicate("x", 257)
    assert ask.(10, "storage/get", %{"key" => key})["error"] == Map.put(invalid, "data", data)

    for {method, id} <-
          Enum.with_index(~w(storage/set storage/get storage/delete storage/list), 11) do
      assert ask.(id, method, [])["error"] == invalid
    end
  end

  test "sends a notification to a connected Extension", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    %{socket: socket} = healthy(ctx)

    assert Client.notify(@identifier, "x/happened", %{a: 1}, ctx.connection_manager) == :ok
    assert_receive {:from_matara, ^socket, %{"method" => "x/happened"} = message}
    refute Map.has_key?(message, "id")

    assert Client.notify("com.example.none", "x/happened", %{}, ctx.connection_manager) ==
             {:error, :not_connected}
  end

  test "sending a notification does not wait for the connection", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    %{socket: socket} = healthy(ctx)
    connection = :ets.lookup_element(ctx.connection_manager, :connections, 2)[@identifier]

    :sys.suspend(connection)
    assert Client.notify(@identifier, "x/happened", %{}, ctx.connection_manager) == :ok
    :sys.resume(connection)

    assert_receive {:from_matara, ^socket, %{"method" => "x/happened"}}
  end

  defp drain_upgrades do
    receive do
      {:extension_upgrade, _path, _authorization} -> drain_upgrades()
    after
      0 -> :ok
    end
  end

  defp wait_until(check, tries \\ 100) do
    cond do
      check.() -> :ok
      tries == 0 -> flunk("never happened")
      true -> Process.sleep(10) && wait_until(check, tries - 1)
    end
  end
end

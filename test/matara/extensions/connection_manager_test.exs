defmodule Matara.Extensions.ConnectionManagerTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureLog

  alias JSONRPC.Error
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias Matara.Extensions.Extension
  alias Matara.Extensions.Redacted
  alias Matara.Extensions.Supervisor, as: ExtensionsSupervisor
  alias MataraWeb.ScriptedExtension

  @identifier "com.example.clone"
  @unavailable "Extension #{@identifier} is unavailable"
  @timings [first_retry: 20, max_retry: 40, ping: 20, silence: 2_000, initialize: 500]
  @slow_retries [first_retry: 150, max_retry: 1_000]
  @unread "The registered Extensions could not be read"

  defmodule Echo do
    @moduledoc false
    @behaviour Matara.Extensions.RequestHandler

    @impl true
    def handle_request(identifier, "echo/say", params),
      do: {:ok, %{from: identifier, params: params}}

    def handle_request(_identifier, "echo/refuse", _params), do: {:error, -32_012, "Not now"}
    def handle_request(_identifier, "echo/crash", _params), do: raise("boom")

    def handle_request(_identifier, "echo/leak", _params),
      do: {:leak, Redacted.wrap("do-not-log")}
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

    start_supervised!({ExtensionsSupervisor, options})
    connection_manager
  end

  defp with_connection_manager(ctx, options \\ []) do
    connection_manager = start_connection_manager(options)
    assert_faults([])
    Map.put(ctx, :connection_manager, connection_manager)
  end

  defp healthy(ctx, result \\ %{}) do
    {socket, request} = connect()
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
      Extensions.register(ctx.owner, identifier, %{"websocket_url" => ctx.url})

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
             %{
               identifier: @identifier,
               hooks: ["workbench/prepare"],
               events: ["workbench/destroyed"],
               depends_on: []
             }
           ]
  end

  test "sends a request and gives its result or error", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request)
    assert_faults([@unavailable])
    assert_faults([])

    task =
      Task.async(fn ->
        Extensions.request(@identifier, "x/y", %{a: 1}, 2_000, ctx.connection_manager)
      end)

    assert_receive {:from_matara, ^socket,
                    %{"method" => "x/y", "id" => id, "params" => %{"a" => 1}}}

    ScriptedExtension.push(socket, %{"jsonrpc" => "2.0", "id" => id, "result" => %{"b" => 2}})
    assert Task.await(task) == {:ok, %{"b" => 2}}

    task =
      Task.async(fn ->
        Extensions.request(@identifier, "x/y", %{}, 2_000, ctx.connection_manager)
      end)

    assert_receive {:from_matara, ^socket, %{"method" => "x/y", "id" => id}}

    ScriptedExtension.push(socket, %{
      "jsonrpc" => "2.0",
      "id" => id,
      "error" => %{"code" => -1, "message" => "no"}
    })

    assert {:error, %Error{code: -1, message: "no"}} = Task.await(task)

    assert Extensions.request(@identifier, "x/y", %{}, 20, ctx.connection_manager) ==
             {:error, :timeout}

    assert Extensions.request("com.example.none", "x/y", %{}, 20, ctx.connection_manager) ==
             {:error, :not_connected}

    ScriptedExtension.push(socket, %{"jsonrpc" => "2.0", "id" => 9, "method" => "x/z"})
    assert_receive {:from_matara, ^socket, %{"id" => 9, "error" => %{"code" => -32_601}}}
  end

  test "connects again after a lost connection", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request)
    assert_faults([@unavailable])
    assert_faults([])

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
      ScriptedExtension.answer_initialize(socket, request, %{
        "hooks" => ["workbench/polish"],
        "events" => ["workbench/painted"],
        "dependsOn" => ["si.arig.matara.gitlab"]
      })

      assert_faults([@unavailable])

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

    assert_faults([@unavailable])
    ctx = healthy(Map.put(ctx, :connection_manager, connection_manager))
    assert [%{identifier: @identifier}] = Extensions.connected(ctx.connection_manager)
  end

  test "retries at once, then waits twice as long each time, also on 401", ctx do
    url = ScriptedExtension.start!(status: 401)
    ctx = with_connection_manager(ctx, timings: @slow_retries)

    capture_log(fn ->
      register(%{ctx | url: url})
      assert_faults([@unavailable])
      [first, second, third, fourth] = for _ <- 1..4, do: upgraded_at()

      assert second - first < 150
      assert third - second >= 140
      assert fourth - third >= 290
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
          {socket, request} = connect()
          ScriptedExtension.answer_initialize(socket, request)
          assert_faults([])
          ScriptedExtension.disconnect(socket)
          assert_faults([@unavailable])
          at
        end

      assert third - second >= 140
      assert fourth - third >= 290
    end)
  end

  test "starts the waits over once a connection has stayed up", ctx do
    ctx = with_connection_manager(ctx, timings: [stable: 50] ++ @slow_retries)
    register(ctx)

    capture_log(fn ->
      for _ <- 1..3, reduce: ctx do
        ctx ->
          ctx = healthy(ctx)
          Process.sleep(100)
          drain_upgrades()
          lost_at = System.monotonic_time(:millisecond)
          ScriptedExtension.disconnect(ctx.socket)
          assert upgraded_at() - lost_at < 150
          ctx
      end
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

    refute Extensions.healthy?(ctx.connection_manager)
  end

  test "an Extension registered before the upgrade does not count for health" do
    Repo.insert!(%Extension{
      identifier: @identifier,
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
    assert Extensions.healthy?(ctx.connection_manager)
    assert Extensions.connected(ctx.connection_manager) == []

    assert Extensions.request(@identifier, "x/y", %{}, 20, ctx.connection_manager) ==
             {:error, :not_connected}

    assert Extensions.notify(@identifier, "x/y", %{}, ctx.connection_manager) ==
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

    set_enabled(ctx, false)
    set_enabled(ctx, true)

    assert_receive {:extension_closed, ^socket}, 2_000
    {socket, request} = connect()
    ScriptedExtension.answer_initialize(socket, request)
    wait_until(fn -> Extensions.healthy?(ctx.connection_manager) end)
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
    {other_socket, request} = connect(other)
    ScriptedExtension.answer_initialize(other_socket, request)
    assert_faults(["Extension #{other} is unavailable"])
    assert_faults([])
    crashing = connection(ctx.connection_manager, @identifier)
    kept = connection(ctx.connection_manager, other)
    refute inspect(:sys.get_state(crashing), limit: :infinity) =~ "Bearer"

    log =
      capture_log(fn ->
        Process.exit(crashing, :kill)
        assert_faults([@unavailable])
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

  test "a restarted ConnectionManager finds the connections it left", ctx do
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
      Extensions.connection_targets()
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

  test "without a ConnectionManager the Extensions are not healthy and say why" do
    refute Extensions.healthy?(:extensions_not_started)
    assert Extensions.faults(:extensions_not_started) == [@unread]
  end

  test "hands an Extension's request to the handler of its method", ctx do
    handlers = Map.new(~w(echo/say echo/refuse echo/crash), &{&1, Echo})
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

    assert entries == [
             %{"key" => "app", "secret" => true},
             %{"key" => "none", "secret" => false}
           ]

    assert %{"error" => %{"code" => -32_602, "data" => %{"errors" => %{"key" => [_]}}}} =
             ask.(9, "storage/get", %{"key" => ""})

    assert %{"result" => %{}} = ask.(7, "storage/delete", %{"key" => "app"})
    assert %{"result" => nil} = ask.(8, "storage/get", %{"key" => "app"})
  end

  test "a crash over an answer keeps its error and prints the answer as redacted", ctx do
    ctx = with_connection_manager(ctx, handlers: %{"echo/leak" => Echo})
    register(ctx)
    %{socket: socket} = healthy(ctx)

    log =
      capture_log(fn ->
        ScriptedExtension.push(socket, %{"jsonrpc" => "2.0", "id" => 1, "method" => "echo/leak"})
        assert_faults([@unavailable])
        healthy(ctx)
      end)

    assert log =~ "** (CaseClauseError) no case clause matching"
    assert log =~ "{:leak, #Redacted<10 bytes>}"
    refute log =~ "do-not-log"
  end

  test "a connection that crashes over a frame logs neither the frame nor its buffers", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    %{socket: socket} = healthy(ctx)

    connection = connection(ctx.connection_manager, @identifier)

    :sys.replace_state(connection, fn state ->
      websocket = Redacted.reveal(state.websocket)
      extensions = [%{module: NoSuchExtension, state: nil}]
      broken = %{websocket | extensions: extensions, private: "buffered-do-not-log"}
      %{state | websocket: Redacted.wrap(broken)}
    end)

    status = inspect(:sys.get_status(connection), limit: :infinity)
    assert status =~ "partial_bytes"
    refute status =~ "do-not-log"

    log =
      capture_log(fn ->
        ScriptedExtension.push(socket, %{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "storage/set",
          "params" => %{"key" => "app", "value" => "do-not-log"}
        })

        assert_faults([@unavailable])
        healthy(ctx)
      end)

    refute log =~ "do-not-log"
    refute log =~ Enum.join(~c"do-not-log", ", ")
    assert log =~ "The connection with Extension #{@identifier} crashed: UndefinedFunctionError"
  end

  test "a crash over a stored value keeps its error and prints the value as redacted", ctx do
    ctx = with_connection_manager(ctx, handlers: %{"storage/set" => NoSuchHandler})
    register(ctx)
    %{socket: socket} = healthy(ctx)

    log =
      capture_log(fn ->
        ScriptedExtension.push(socket, %{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "storage/set",
          "params" => %{"key" => "app", "value" => "do-not-log"}
        })

        assert_receive {:from_matara, ^socket, %{"id" => 1, "error" => _}}, 2_000
      end)

    refute log =~ "do-not-log"
    assert log =~ "NoSuchHandler.handle_request"
    assert log =~ "#Redacted<>"
  end

  test "sends a notification to a connected Extension", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    %{socket: socket} = healthy(ctx)

    assert Extensions.notify(@identifier, "x/happened", %{a: 1}, ctx.connection_manager) == :ok
    assert_receive {:from_matara, ^socket, %{"method" => "x/happened"} = message}
    refute Map.has_key?(message, "id")

    assert Extensions.notify("com.example.none", "x/happened", %{}, ctx.connection_manager) ==
             {:error, :not_connected}
  end

  test "sending a notification does not wait for the connection", ctx do
    ctx = with_connection_manager(ctx)
    register(ctx)
    %{socket: socket} = healthy(ctx)
    connection = :ets.lookup_element(ctx.connection_manager, :connections, 2)[@identifier]

    :sys.suspend(connection)
    assert Extensions.notify(@identifier, "x/happened", %{}, ctx.connection_manager) == :ok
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

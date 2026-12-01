defmodule MataraWeb.EndpointTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Plug.Test

  alias MataraWeb.Endpoint

  test "R5 accepts both loopback origins at the public port and rejects unrelated origins" do
    public_port = 18_380

    env = %{
      "DATABASE_URL" => "ecto://localhost/matara",
      "SECRET_KEY_BASE" => Endpoint.config(:secret_key_base),
      "MATARA_SECRETS_KEY" => Application.fetch_env!(:matara, :secrets_key),
      "PHX_HOST" => "localhost",
      "PHX_SCHEME" => "http",
      "PHX_PUBLIC_PORT" => Integer.to_string(public_port),
      "PORT" => "4000"
    }

    previous_env = Enum.map(env, fn {key, _value} -> {key, System.get_env(key)} end)
    on_exit(fn -> System.put_env(previous_env) end)
    System.put_env(env)

    runtime_path = Path.expand("../../config/runtime.exs", __DIR__)
    production_config = Config.Reader.read!(runtime_path, env: :prod)[:matara][Endpoint]

    test_config = Application.fetch_env!(:matara, Endpoint)

    restore_config =
      Keyword.merge(test_config,
        url: Endpoint.config(:url),
        check_origin: Endpoint.config(:check_origin)
      )

    on_exit(fn -> Endpoint.config_change([{Endpoint, restore_config}], []) end)

    origin_config = Keyword.take(production_config, [:url, :check_origin])
    Endpoint.config_change([{Endpoint, Keyword.merge(test_config, origin_config)}], [])

    for host <- ["localhost", "127.0.0.1"] do
      assert %Plug.Conn{state: :upgraded} = websocket_request("http://#{host}:#{public_port}")
    end

    capture_log(fn ->
      assert %Plug.Conn{status: 403} =
               websocket_request("http://unrelated.example:#{public_port}")
    end)
  end

  test "a release refuses to start without a long enough MATARA_SECRETS_KEY" do
    env = %{
      "DATABASE_URL" => "ecto://localhost/matara",
      "SECRET_KEY_BASE" => Endpoint.config(:secret_key_base)
    }

    previous_env =
      Enum.map(Map.keys(env) ++ ["MATARA_SECRETS_KEY"], &{&1, System.get_env(&1)})

    on_exit(fn -> System.put_env(previous_env) end)
    System.put_env(env)
    runtime_path = Path.expand("../../config/runtime.exs", __DIR__)

    System.delete_env("MATARA_SECRETS_KEY")

    assert_raise RuntimeError, ~r/MATARA_SECRETS_KEY is missing/, fn ->
      Config.Reader.read!(runtime_path, env: :prod)
    end

    System.put_env("MATARA_SECRETS_KEY", "too-short")

    assert_raise RuntimeError, ~r/MATARA_SECRETS_KEY is too short.*32 characters/s, fn ->
      Config.Reader.read!(runtime_path, env: :prod)
    end
  end

  defp websocket_request(origin) do
    url = Endpoint.url()
    conn = conn(:get, url <> "/live/websocket")

    headers = [
      {"host", URI.parse(url).authority},
      {"origin", origin},
      {"connection", "Upgrade"},
      {"upgrade", "websocket"},
      {"sec-websocket-key", "dGhlIHNhbXBsZSBub25jZQ=="},
      {"sec-websocket-version", "13"}
    ]

    Endpoint.call(%{conn | req_headers: headers}, Endpoint.init([]))
  end
end

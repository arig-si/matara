ExUnit.start(exclude: [:slow], assert_receive_timeout: 1_000)
Ecto.Adapters.SQL.Sandbox.mode(Matara.Repo, :manual)

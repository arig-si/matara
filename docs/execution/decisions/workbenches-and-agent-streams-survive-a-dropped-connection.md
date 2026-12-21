# Workbenches and agent streams survive a dropped connection

A network blip must not interrupt a running *Turn*. The provider keeps *Workbenches* and agents when the connection drops, and keeps a bounded amount of undelivered messages. Neither side knows which of the last messages arrived, so each message is numbered in its direction, and `agent/attach` says the last number each side received.

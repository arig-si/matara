<script lang="ts">
  import type { Live } from 'live_svelte'
  import LogIn from './LogIn.svelte'

  interface Props {
    email: string
    signedIn: boolean
    mailbox: boolean
    live?: Live
  }

  let { email, signedIn, mailbox, live }: Props = $props()
</script>

<LogIn {email} {signedIn} {mailbox} onSendLink={(email) => live?.pushEvent('send-link', { email })} />

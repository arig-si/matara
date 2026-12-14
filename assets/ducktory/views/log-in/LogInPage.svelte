<script lang="ts">
  import type { Live } from 'live_svelte'
  import LogIn from './LogIn.svelte'

  interface Props {
    email: string
    signedIn: boolean
    logInAction: string
    mailboxHref: string | null
    live?: Live
  }

  let { email, signedIn, logInAction, mailboxHref, live }: Props = $props()
</script>

<LogIn {email} {signedIn} {logInAction} {mailboxHref} onSendLink={(email) => live?.pushEvent('send-link', { email })} />

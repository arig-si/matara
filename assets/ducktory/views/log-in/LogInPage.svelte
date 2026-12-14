<script lang="ts">
  import type { Live } from 'live_svelte'
  import LogIn from './LogIn.svelte'

  interface Props {
    email: string
    signedIn: boolean
    logInAction: string
    emailLogIn: boolean
    mailboxHref: string | null
    live?: Live
  }

  let { email, signedIn, logInAction, emailLogIn, mailboxHref, live }: Props = $props()
</script>

<LogIn {email} {signedIn} {logInAction} {emailLogIn} {mailboxHref} onSendLink={(email) => live?.pushEvent('send-link', { email })} />

<script lang="ts">
  import { SettingsIcon, LogOutIcon } from '@lucide/svelte'
  import {
    ButtonLink,
    Menu,
    MenuContent,
    MenuGroup,
    MenuGroupLabel,
    MenuItem,
    MenuSeparator,
    MenuTrigger,
    TopBar,
  } from '../../design-system'
  import HttpForm from './HttpForm.svelte'
  import { navigate } from './links'

  interface Props {
    links: { label: string; href: string; current: boolean; count: number }[]
    email: string | null
  }

  let { links, email }: Props = $props()

  let logout = $state<HTMLFormElement>()

  const topBarLinks = $derived(
    links.map(({ label, href, current, count }) => ({
      label,
      link: navigate(href),
      current,
      count,
      countLabel: `Needs you: ${count}`,
    })),
  )
</script>

<TopBar home={navigate('/')} links={topBarLinks}>
  {#snippet end()}
    {#if email}
      <Menu>
        <MenuTrigger aria-label="Account" variant="outline" size="icon-sm" round>
          {email.charAt(0).toUpperCase()}
        </MenuTrigger>
        <MenuContent>
          <MenuGroup>
            <MenuGroupLabel verbatim>{email}</MenuGroupLabel>
            <MenuItem value="settings">
              {#snippet render({ props })}
                <a {...props} {...navigate('/users/settings')}><SettingsIcon /> Settings</a>
              {/snippet}
            </MenuItem>
          </MenuGroup>
          <MenuSeparator />
          <MenuItem value="log-out" onSelect={() => logout?.requestSubmit()}><LogOutIcon /> Log out</MenuItem>
        </MenuContent>
      </Menu>
      <HttpForm action="/users/log-out" method="delete" bind:element={logout} hidden />
    {:else}
      <ButtonLink {...navigate('/users/log-in')} variant="outline" size="sm">Log in</ButtonLink>
    {/if}
  {/snippet}
</TopBar>

<script lang="ts">
  import { SettingsIcon, LogOutIcon } from '@lucide/svelte'
  import {
    ButtonLink,
    Menu,
    MenuContent,
    MenuGroup,
    MenuGroupLabel,
    MenuItem,
    MenuTrigger,
    MenuSeparator,
    TopBar,
  } from '../../design-system'
  import HttpForm from './HttpForm.svelte'
  import { navigate } from './links'

  interface Props {
    links: { label: string; href: string; current: boolean }[]
    email: string | null
    homeHref: string
    settingsHref: string
    logInHref: string
    logOutAction: string
    faults?: string[]
  }

  let { links, email, homeHref, settingsHref, logInHref, logOutAction, faults = [] }: Props = $props()

  let logout = $state<HTMLFormElement>()

  const topBarLinks = $derived(
    links.map(({ label, href, current }) => ({
      label,
      link: navigate(href),
      current,
    })),
  )
</script>

<TopBar home={navigate(homeHref)} links={topBarLinks}>
  {#snippet end()}
    {#if faults.length}
      <Menu>
        <MenuTrigger aria-label="Extensions are not healthy" variant="ghost" size="icon-sm">
          <span class="size-3 rounded-full bg-destructive" aria-hidden="true"></span>
        </MenuTrigger>
        <MenuContent>
          {#each faults as fault (fault)}
            <MenuGroup>
              <MenuGroupLabel variant="email">{fault}</MenuGroupLabel>
            </MenuGroup>
          {/each}
        </MenuContent>
      </Menu>
    {/if}
    {#if email}
      <Menu>
        <MenuTrigger aria-label="Account" variant="avatar">
          {email.charAt(0).toUpperCase()}
        </MenuTrigger>
        <MenuContent>
          <MenuGroup>
            <MenuGroupLabel variant="email">{email}</MenuGroupLabel>
            <MenuItem value="settings">
              {#snippet render({ props })}
                <a {...props} {...navigate(settingsHref)}><SettingsIcon /> Settings</a>
              {/snippet}
            </MenuItem>
          </MenuGroup>
          <MenuSeparator />
          <MenuItem value="log-out" onSelect={() => logout?.requestSubmit()}><LogOutIcon /> Log out</MenuItem>
        </MenuContent>
      </Menu>
      <HttpForm action={logOutAction} method="delete" bind:element={logout} hidden />
    {:else}
      <ButtonLink {...navigate(logInHref)} variant="outline" size="sm">Log in</ButtonLink>
    {/if}
  {/snippet}
</TopBar>

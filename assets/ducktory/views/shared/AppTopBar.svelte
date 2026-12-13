<script lang="ts">
  import { SettingsIcon, LogOutIcon } from '@lucide/svelte'
  import {
    Menu,
    MenuContent,
    MenuGroup,
    MenuGroupLabel,
    MenuItem,
    MenuSeparator,
    MenuTrigger,
    TopBar,
    buttonVariants,
  } from '../../design-system'
  import HttpForm from './HttpForm.svelte'
  import { navigate } from './links'

  interface Props {
    section: 'orders' | 'floors' | null
    needsYou: number
    email: string | null
  }

  let { section, needsYou, email }: Props = $props()

  let logout = $state<HTMLFormElement>()

  const links = $derived(
    email
      ? [
          {
            label: 'Work Orders',
            link: navigate('/orders'),
            current: section === 'orders',
            count: needsYou,
            countLabel: `Needs you: ${needsYou}`,
          },
          { label: 'Floors', link: navigate('/floors'), current: section === 'floors' },
        ]
      : [],
  )
</script>

<TopBar home={navigate('/')} {links}>
  {#snippet end()}
    {#if email}
      <Menu>
        <MenuTrigger aria-label="Account" class={buttonVariants({ variant: 'outline', size: 'icon-sm', class: 'rounded-full' })}>
          {email.charAt(0).toUpperCase()}
        </MenuTrigger>
        <MenuContent class="max-w-72">
          <MenuGroup>
            <MenuGroupLabel class="normal-case tracking-normal wrap-anywhere">{email}</MenuGroupLabel>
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
      <HttpForm action="/users/log-out" method="delete" bind:element={logout} class="hidden" />
    {:else}
      <a {...navigate('/users/log-in')} class={buttonVariants({ variant: 'outline', size: 'sm' })}>Log in</a>
    {/if}
  {/snippet}
</TopBar>

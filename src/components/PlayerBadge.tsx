import { Mascot } from './Arcade'
import { cn } from '@hanskristoffer/nitro-kit'
import { Text, View } from '@nucss/nitro-ui'
import { getPlayerDisplay } from '~/darts/playerStorage'
import type { Player } from '~/darts/types'

export interface PlayerBadgeProps {
  player: Pick<Player, 'name' | 'nickname' | 'avatarColor'>
  size?: 'sm' | 'md' | 'lg'
  showAvatar?: boolean
  highlight?: boolean
  className?: string
}

/**
 * Displays a player with their nickname prominently when set, and their real name
 * rendered small right beside it (or just their real name when no nickname is set).
 */
export function PlayerBadge({
  player,
  size = 'md',
  showAvatar = true,
  highlight = false,
  className,
}: PlayerBadgeProps) {
  const display = getPlayerDisplay(player)

  const avatarDim = size === 'lg' ? 54 : size === 'sm' ? 32 : 40
  const primaryClass =
    size === 'lg' ? 'text-xl font-bold' : size === 'sm' ? 'text-sm font-semibold' : 'text-base font-bold'
  const secondaryClass = size === 'lg' ? 'text-sm' : 'text-xs'

  return (
    <View className={cn('flex flex-row items-center gap-2.5', className)}>
      {showAvatar ? <Mascot color={display.color} size={avatarDim} /> : null}
      <View className="flex flex-row items-baseline shrink min-w-0 gap-1.5">
        <Text
          numberOfLines={1}
          className={cn(primaryClass, 'shrink min-w-0', highlight ? 'text-gold' : 'text-foreground')}
        >
          {display.primary}
        </Text>
        {display.secondary ? (
          <Text
            numberOfLines={1}
            className={cn(secondaryClass, 'text-muted font-medium shrink min-w-0')}
          >
            {display.secondary}
          </Text>
        ) : null}
      </View>
    </View>
  )
}

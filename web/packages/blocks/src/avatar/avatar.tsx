/**
 * Copyright (c) 2023-present Plane Software, Inc. and contributors
 * SPDX-License-Identifier: AGPL-3.0-only
 * See the LICENSE file for details.
 */

import { Avatar as PropelAvatar } from "@makeplane/propel/components/avatar";
import type { AvatarProps as PropelAvatarProps } from "@makeplane/propel/components/avatar";
import { createAvatarDataUri } from "inkfolk";

export type AvatarProps = PropelAvatarProps & {
  /** Portrait seed, for people. Defaults to `alt`; pass `""` for non-people to keep the initials. */
  name?: string | null;
};

// ponytail: unbounded cache, bounded in practice by the number of people in a session
const portraits = new Map<string, string>();

function portraitFor(name: string): string {
  const seed = name.trim().toLowerCase().slice(0, 128);
  if (!seed) return "";
  let uri = portraits.get(seed);
  if (!uri) {
    uri = createAvatarDataUri({ style: "folk", seed, size: 96, motion: false });
    portraits.set(seed, uri);
  }
  return uri;
}

/** A person's avatar: uploaded photo, else an Inkfolk portrait, else propel's initials or icon. */
export function Avatar({ name, alt, fallback, ...props }: AvatarProps) {
  const portrait = portraitFor(name ?? alt ?? "");

  return (
    <PropelAvatar
      {...props}
      alt={alt}
      // The fallback is what shows while the photo is missing, loading or broken.
      fallback={
        portrait ? <img src={portrait} alt="" className="size-full rounded-[inherit] object-cover" /> : fallback
      }
    />
  );
}

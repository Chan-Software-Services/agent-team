/// <reference types="node" />
/// <amd-module name="main" />
/* eslint-disable no-console */
/* eslint-enable no-console */
/* eslint no-var: "error" */
/* global window */
/* globals document */
// @ts-expect-error the types are wrong
// @ts-ignore
// @ts-nocheck
// @ts-check
// prettier-ignore
/* istanbul ignore next */
/* c8 ignore next */
/* v8 ignore next */
// @vitest-environment jsdom
/** @jest-environment node */
export const page = () => import(/* @vite-ignore */ "./page");
export const part = () => import(/* webpackChunkName: "part" */ "./part");
export const made = /*#__PURE__*/ make();
export const other = /* @__PURE__ */ make();
/*#__NO_SIDE_EFFECTS__*/
export function make() {}
// biome-ignore lint: it is wanted
// oxlint-disable-next-line
// deno-lint-ignore no-explicit-any

// The <reference types="node" /> line above is needed.
// <reference types="two-slashes" />
// Turn eslint-disable off again later.

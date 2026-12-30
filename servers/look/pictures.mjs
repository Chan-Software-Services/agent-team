// The browser of the pictures: it draws a page's picture and says what is wrong with it, and it
// puts the team's words around a picture on a page of the team's own.
import { setTimeout as pause } from "node:timers/promises";
import { pinned, refuse } from "./common.mjs";
import { TALLEST, sizeOf, titleOf } from "./shots.mjs";

const PHONE = 640;
const PATIENCE = 20_000;
const LOADS = 4;
const BETWEEN_LOADS = 500;

// Starts the browser at the first picture that needs it, since a kept one needs none.
export function studio() {
  let started;
  const start = async () => {
    const { chromium } = await pinned("playwright-core");
    let browser;
    try {
      browser = await chromium.launch();
    } catch (error) {
      if (!/Executable doesn't exist/.test(error.message)) throw error;
      refuse("no browser for the pictures: run toolkits/frontend/scripts/proto install");
    }
    const context = await browser.newContext({ deviceScaleFactor: 1, offline: true });
    return { browser, table: await context.newPage() };
  };
  const ready = () => (started ??= start());

  return {
    // The page at the address `addressOf` gives, as { picture, problems }.
    async draw(addressOf, { width, height, scale, full, query }) {
      const { browser, table } = await ready();
      const isPhone = width <= PHONE;
      const context = await browser.newContext({
        viewport: { width, height }, deviceScaleFactor: scale, isMobile: isPhone, hasTouch: isPhone,
      });
      try {
        const page = await context.newPage();
        page.setDefaultTimeout(PATIENCE);
        const problems = [];
        page.on("pageerror", (error) => problems.push(`the page raised an error: ${error.message}`));
        await page.addInitScript(() => {
          window.lookRefused = [];
          document.addEventListener("securitypolicyviolation", ({ effectiveDirective, blockedURI }) =>
            window.lookRefused.push(`${effectiveDirective} ${blockedURI.slice(0, 200)}`));
        });
        await load(page, () => addressOf() + (query && `?${query.replace(/^\?/, "")}`));
        // Room kept for a scroll bar the picture has none of is an empty strip at its edge.
        await page.addStyleTag({ content: "*{scrollbar-gutter:auto!important}" });
        const seen = await page.evaluate(settled);
        for (const refused of new Set(seen.refused)) {
          problems.push(`the page's headers refused ${refused}`);
        }
        if (seen.wide > seen.width) {
          problems.push(`the page scrolls sideways: ${seen.wide} pixels wide in ${seen.width}`);
        }
        const isTooTall = full && seen.tall * scale > TALLEST;
        if (isTooTall) {
          problems.push(`the whole page is ${seen.tall} pixels tall, over ${TALLEST} at scale `
            + `${scale}: this is its first screen; take it at a smaller scale`);
        }
        const picture = await page.screenshot({
          fullPage: full && !isTooTall, animations: "disabled",
        });
        if (await table.evaluate(isFlat, asUrl(picture))) problems.push("it is one flat colour");
        return { picture, problems };
      } finally {
        await context.close();
      }
    },

    isFlat: async (picture) => (await ready()).table.evaluate(isFlat, asUrl(picture)),

    // The picture under a strip with its option, view and caption; `width` scales it.
    async labelled(picture, entry, width = sizeOf(picture).width) {
      return laidOut((await ready()).table, [{
        picture: asUrl(picture), width, scale: entry.scale,
        strip: { name: titleOf(entry), caption: entry.caption },
      }]);
    },

    // Pictures of one width beside each other, each under its title.
    async beside(columns, scale) {
      return laidOut((await ready()).table, columns.map(({ picture, title }) => ({
        picture: asUrl(picture), width: sizeOf(picture).width, title, scale,
      })));
    },

    async close() {
      if (started) await (await started.catch(() => null))?.browser.close();
    },
  };
}

// Loads a page of the tool's own. Chrome drops a load, a loopback one too, when a network interface
// of the machine comes or goes, so that one is tried again, at a new address: a page's address
// answers once, and the dropped load may have been the one it answered.
export async function load(page, addressOf) {
  for (let left = LOADS - 1; ; left -= 1) {
    try {
      return await page.goto(addressOf());
    } catch (error) {
      if (!left || !error.message.includes("net::ERR_NETWORK_CHANGED")) throw error;
      await pause(BETWEEN_LOADS);
    }
  }
}

const asUrl = (picture) => `data:image/png;base64,${picture.toString("base64")}`;

async function laidOut(table, columns) {
  const { width, height } = await table.evaluate(layOut, columns);
  if (Math.max(width, height) > 16_384) {
    refuse(`a picture of ${width} by ${height} pixels is too large: take it at a smaller scale`);
  }
  await table.setViewportSize({ width, height: Math.min(height, 1000) });
  return table.screenshot({ fullPage: true });
}

// The functions below run in the browser.

async function settled() {
  await document.fonts.ready;
  await Promise.all([...document.images].map((image) => image.decode().catch(() => {})));
  await new Promise((drawn) => requestAnimationFrame(() => requestAnimationFrame(drawn)));
  const root = document.documentElement;
  // The body's own overflow is the window's when the root sets none.
  const [rootWay, bodyWay] = [root, document.body].map((element) =>
    getComputedStyle(element).overflowX);
  const isStill = ["hidden", "clip"].includes(rootWay === "visible" ? bodyWay : rootWay);
  return {
    refused: window.lookRefused, width: root.clientWidth, tall: root.scrollHeight,
    wide: isStill ? 0 : root.scrollWidth,
  };
}

async function isFlat(url) {
  const image = new Image();
  image.src = url;
  await image.decode();
  const band = 512;
  const canvas = new OffscreenCanvas(image.naturalWidth, Math.min(band, image.naturalHeight));
  const context = canvas.getContext("2d", { willReadFrequently: true });
  let first;
  for (let top = 0; top < image.naturalHeight; top += band) {
    const height = Math.min(band, image.naturalHeight - top);
    context.drawImage(image, 0, -top);
    const colors = new Uint32Array(
      context.getImageData(0, 0, image.naturalWidth, height).data.buffer);
    first ??= colors[0];
    if (colors.some((color) => color !== first)) return false;
  }
  return true;
}

async function layOut(columns) {
  const make = (into, name, style, text = "") => {
    const element = document.createElement(name);
    Object.assign(element.style, style);
    element.textContent = text;
    into.append(element);
    return element;
  };
  // A picture under words of a broken height would be drawn between two pixels.
  const whole = (element) => Object.assign(element.style, {
    boxSizing: "border-box", height: `${Math.ceil(element.getBoundingClientRect().height)}px`,
  });
  document.body.replaceChildren();
  Object.assign(document.body.style, { margin: "0", background: "#fff" });
  const row = make(document.body, "div", {
    display: "flex", alignItems: "flex-start", width: "max-content", background: "#fff",
  });
  const images = [];
  for (const { picture, width, strip, title, scale } of columns) {
    const gap = columns.length > 1 ? 12 * scale : 0;
    const column = make(row, "div", { width: `${width}px`, padding: `${gap}px` });
    const words = {
      font: `${14 * scale}px/1.4 "Liberation Sans", Arial, sans-serif`, overflowWrap: "anywhere",
      padding: `${6 * scale}px ${10 * scale}px`,
    };
    if (title) {
      whole(make(column, "div", {
        ...words, padding: `0 0 ${gap}px`, color: "#111", fontWeight: "700",
        fontSize: `${20 * scale}px`,
      }, title));
    }
    if (strip) {
      const label = make(column, "div", { ...words, background: "#1f2328", color: "#fff" });
      make(label, "b", { marginRight: "0.8em" }, strip.name);
      label.append(strip.caption);
      whole(label);
    }
    const image = make(column, "img", { display: "block", width: `${width}px` });
    image.src = picture;
    images.push(image.decode());
  }
  await Promise.all(images);
  const { width, height } = row.getBoundingClientRect();
  return { width: Math.ceil(width), height: Math.ceil(height) };
}

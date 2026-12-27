export function aFunction() {}

export function* aGenerator() {}

export class AClass {
  aMethod() {}
}

export abstract class AnAbstractClass {}

export interface AnInterface {
  member: string;
}

export type AnAlias = string;

export enum AnEnum {
  One,
}

export const outer = {
  inner() {},
};

const { destructured } = outer;

export function loose() {
  const local = 1;
  return local;
}

import ts4 from '@herp-inc/tsconfig.json/ts4.4' with { type: 'json' };

if (ts4.extends !== '../base/tsconfig.json') {
  throw new Error(`unexpected @herp-inc/tsconfig.json/ts4.4: ${JSON.stringify(ts4)}`);
}
console.log('ok');
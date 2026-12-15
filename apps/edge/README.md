# helder-edge

Fast, tiny **WinterCG** JavaScript runtime powered by Helder's 64-bit NaN-boxed VM and Tier-1/Tier-2 SSA JIT.

## Build & Run

```sh
node apps/edge/build.mjs --force
./bin/helder-edge -v
./bin/helder-edge script.js
./bin/helder-edge module.mjs
./bin/helder-edge -e "console.log(1 + 2)"
```

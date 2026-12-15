| # | Claim | Location | Verdict | Source / evidence |
|---|-------|----------|---------|-------------------|
| 1 | Seven guesses are always enough to find a number from 1 to 100 by halving. | #guess | supported | Arithmetic: 2^7 = 128 is at least 100, and 2^6 = 64 is less. |
| 2 | Binary search needs at most the base-2 logarithm of n, rounded down, plus one comparisons. | #steps | supported | Knuth, The Art of Computer Programming, vol. 3, 2nd ed., section 6.2.1. |
| 3 | Sixteen items take at most 5 steps and a million at most 20. | #steps | supported | Arithmetic: log2 16 = 4; 2^19 = 524,288 and 2^20 = 1,048,576, so the floor of log2 1,000,000 is 19. |
| 4 | Finding 62 in the demo's list takes four steps, and reading from the left would take thirteen. | #halving | supported | The demo's list: the middles are 34, 58, 70 and 62; 62 is the thirteenth item. |
| 5 | Binary search works only on a sorted list. | #needs | supported | Knuth, The Art of Computer Programming, vol. 3, 2nd ed., section 6.2.1, which defines it on an ordered table. |
| 6 | On a linked list, walking to the middle costs more than the search saves. | #needs | supported | Walking to each middle passes n/2, then n/4, and so on links, about n in all, as many as reading the list from the start. |
| 7 | Reading a list one by one from the start can take as many steps as there are items. | #steps | supported | Knuth, The Art of Computer Programming, vol. 3, 2nd ed., section 6.1, on sequential search: an unsuccessful search compares with all n items. |
| 8 | A search for 4 in 9, 2, 7, 4, 1 drops 4 and reports it missing. | #needs | supported | Worked through by the demo's rule: the middles are 7 and then 9, both more than 4. |

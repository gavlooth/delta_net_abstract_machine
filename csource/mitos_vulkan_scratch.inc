/* A scratch view is a C pointer or a GLSL word offset, never a GLSL array
 * parameter (which would copy the entire worklist at every helper call).
 * C keeps automatic storage and remains reentrant; only serial device rules
 * borrow the practical region of the existing scheduler descriptor. */
#include "../shaders/delta_net_kernels.h"
#ifdef MV_DEVICE_SCHEDULE
#define MV_LOCAL(name,count,offset) uint name=(offset)
#define MV_REF(name) uint name
#define MV_AT(name,index) s[(name)+(index)]
#define MV_SLICE(name,index) ((name)+(index))
#else
#define MV_LOCAL(name,count,offset) uint name[count]
#define MV_REF(name) uint *name
#define MV_AT(name,index) name[index]
#define MV_SLICE(name,index) (&name[index])
#endif
/* Coordinate origins retain all 64 bits, packed into the same uint-word view
 * on both backends. The adjacent branch-index view is disjoint. */
uint64_t mv_scratch64(CX MV_REF(words),uint index) {
 return uint64_t(MV_AT(words,index*2u)) | (uint64_t(MV_AT(words,index*2u+1u))<<32);
}
void mv_scratch_set64(CX MV_REF(words),uint index,uint64_t value) {
 MV_AT(words,index*2u)=uint(value);MV_AT(words,index*2u+1u)=uint(value>>32);
}

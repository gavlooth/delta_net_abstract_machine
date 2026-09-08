module delta_net_abstract_machine;
import std::io;
fn int main()
{
 usz pool;
 usz worker;
 usz job;
 usz stack;
 delta_cpu_proof_sizes(&pool, &worker, &job, &stack);
 io::printfn("pool=%d worker=%d job=%d stack=%d",pool,worker,job,stack);
 return 0;
}

module delta_net_abstract_machine;
import std::io;

fn int main()
{
 const usz SAMPLES = 1_000_000;
 long switch_elapsed;
 long lane_elapsed;
 delta_cpu_attr_calibrate(SAMPLES, &switch_elapsed, &lane_elapsed);
 io::printfn("samples=%d switch_total_ns=%d switch_mean_ns=%d lane_total_ns=%d lane_mean_ns=%d",SAMPLES,switch_elapsed,switch_elapsed / (long)SAMPLES,lane_elapsed,lane_elapsed / (long)SAMPLES);
 return 0;
}
